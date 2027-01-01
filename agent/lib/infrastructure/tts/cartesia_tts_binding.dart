part of 'cloud_tts_bindings.dart';

/// Cartesia, official pages read 2027-01-01:
/// https://docs.cartesia.ai/api-reference/tts/bytes
/// (`POST https://api.cartesia.ai/tts/bytes`, header `Cartesia-Version:
/// 2026-08-14`, `output_format {container: raw, encoding: pcm_s16le,
/// sample_rate: 24000}`), https://docs.cartesia.ai/api-reference/voices/list
/// (`GET /voices`, `limit` 1..100, `data[]` with `id`, `name`, `language`,
/// `gender` and `accents[].accent`/`locale`), and
/// https://docs.cartesia.ai/pricing (credits are used only by successful TTS,
/// STT and Infill requests, so the bounded `GET /voices?limit=1` key check
/// spends none). The task's working header `X-API-Key` carries the key here,
/// never a URL, log or error. The offline fixture is
/// `agent/test/tts/fixtures/cartesia_voices.json`; no live or paid request
/// was made.

/// Template id of the Cartesia voice-only connection.
const String kCartesiaTemplateId = 'cartesia';
const String kCartesiaTtsOrigin = 'https://api.cartesia.ai';
const String kCartesiaTtsApiKeyHeader = 'X-API-Key';
const String kCartesiaVersionHeader = 'Cartesia-Version';
const String kCartesiaApiVersion = '2026-08-14';
const String kCartesiaDefaultModel = 'sonic-3.6';
const int kCartesiaTtsMaxCharacters = 2000;
const String _cartesiaTtsPath = '/tts/bytes';
const String _cartesiaVoicesPath = '/voices';

class _CartesiaTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: 'sonic-3.6', name: 'Sonic 3.6'),
    (id: 'sonic-3.5', name: 'Sonic 3.5'),
    (id: 'sonic-3', name: 'Sonic 3'),
    (id: 'sonic-latest', name: 'Sonic Latest'),
  ];

  final _BoundListCache<List<CloudTtsVoice>> _cache =
      _BoundListCache<List<CloudTtsVoice>>();

  @override
  String get templateId => kCartesiaTemplateId;

  @override
  String get origin => kCartesiaTtsOrigin;

  @override
  int get maxCharacters => kCartesiaTtsMaxCharacters;

  @override
  String get defaultModel => kCartesiaDefaultModel;

  /// Account voices are chosen by id; there is no fixed default voice.
  @override
  String get defaultVoice => '';

  @override
  List<CloudTtsModel> get models => _models;

  @override
  bool get listsAccountVoices => true;

  @override
  bool get requiresCompleteHttpFrame => true;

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
      path: _cartesiaTtsPath,
      headers: {
        'content-type': 'application/json',
        kCartesiaTtsApiKeyHeader: apiKey,
        kCartesiaVersionHeader: kCartesiaApiVersion,
      },
      body: {
        'model_id': model,
        'transcript': text,
        'voice': {'id': voice},
        'output_format': {
          'container': 'raw',
          'encoding': 'pcm_s16le',
          'sample_rate': kTtsSampleRate,
        },
      },
    );
  }

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: _cartesiaVoicesPath,
    query: const {'limit': '1'},
    headers: {
      kCartesiaTtsApiKeyHeader: apiKey,
      kCartesiaVersionHeader: kCartesiaApiVersion,
    },
  );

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
      cacheKey: '$kCartesiaTemplateId:$providerId',
      credential: apiKey,
      spec: CloudTtsGetSpec(
        path: _cartesiaVoicesPath,
        query: const {'limit': '$kCloudTtsVoiceListCap'},
        headers: {
          kCartesiaTtsApiKeyHeader: apiKey,
          kCartesiaVersionHeader: kCartesiaApiVersion,
        },
      ),
      parse: (json) => _orderedCloudVoices(_parseCartesiaVoices(json)),
      get: get,
      now: now,
    );
  }
}

List<CloudTtsVoice> _parseCartesiaVoices(Object? json) {
  if (json is! Map) {
    throw const TtsException('failed', 'unreadable voice list');
  }
  final raw = json['data'];
  if (raw is! List) {
    throw const TtsException('failed', 'unreadable voice list');
  }
  final voices = <CloudTtsVoice>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final id = entry['id'];
    if (id is! String || id.isEmpty) continue;
    final rawName = entry['name'];
    final name = rawName is String && rawName.isNotEmpty ? rawName : id;
    final tokens = <String>[];
    void addToken(Object? value) {
      if (value is! String) return;
      final token = value.trim();
      if (token.isNotEmpty && !tokens.contains(token)) tokens.add(token);
    }

    addToken(entry['language']);
    final accents = entry['accents'];
    if (accents is List) {
      for (final accent in accents) {
        if (accent is! Map) continue;
        addToken(accent['accent']);
        addToken(accent['locale']);
      }
    }
    final rawGender = entry['gender'];
    final gender = rawGender is String && rawGender.trim().isNotEmpty
        ? rawGender.trim()
        : null;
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
