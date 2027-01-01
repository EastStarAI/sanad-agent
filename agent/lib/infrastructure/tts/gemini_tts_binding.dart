part of 'cloud_tts_bindings.dart';

/// Gemini speech generation, official pages read 2027-01-01:
/// https://ai.google.dev/gemini-api/docs/speech-generation and the
/// Interactions API schema https://ai.google.dev/api/interactions
/// (`InteractionSseEvent`: `step.delta` with an `audio` delta carrying base64
/// `data` and `mime_type` `audio/l16`; `interaction.completed` ends the
/// answer; `error` refuses it). The offline fixture
/// `agent/test/tts/fixtures/gemini_sse_stream.txt` holds that shape; no live
/// request was made. The language table lists Egyptian Arabic for both
/// `gemini-3.8-flash-tts` and `gemini-3.8-flash-lite-tts`.

/// Template id of the Gemini connection.
const String kGeminiTemplateId = 'gemini';
const String kGeminiFlashLiteTtsModel = 'gemini-3.8-flash-lite-tts';
const String kGeminiFlashTtsModel = 'gemini-3.8-flash-tts';
const String kGeminiDefaultVoice = 'Kore';
const String kGeminiTtsOrigin = 'https://generativelanguage.googleapis.com';
const String kGeminiTtsPath = '/v1beta/interactions';
const String kGeminiTtsApiKeyHeader = 'x-goog-api-key';

/// Largest text one Gemini request carries: the sentence bound the read-aloud
/// owner already enforces, far below the 8,192-token input limit.
const int kGeminiTtsMaxCharacters = 2000;

/// Languages the Gemini TTS language table lists for both 3.8 models; the
/// page states them per model, not per voice.
const List<String> _geminiLanguages = ['ar-EG', 'ar', 'en'];

/// The 30 prebuilt names, with gender from the Chirp 3: HD voice-options table.
const Map<String, String> _geminiVoiceGenders = {
  'Zephyr': 'female',
  'Puck': 'male',
  'Charon': 'male',
  'Kore': 'female',
  'Fenrir': 'male',
  'Leda': 'female',
  'Orus': 'male',
  'Aoede': 'female',
  'Callirrhoe': 'female',
  'Autonoe': 'female',
  'Enceladus': 'male',
  'Iapetus': 'male',
  'Umbriel': 'male',
  'Algieba': 'male',
  'Despina': 'female',
  'Erinome': 'female',
  'Algenib': 'male',
  'Rasalgethi': 'male',
  'Laomedeia': 'female',
  'Achernar': 'female',
  'Alnilam': 'male',
  'Schedar': 'male',
  'Gacrux': 'female',
  'Pulcherrima': 'female',
  'Achird': 'male',
  'Zubenelgenubi': 'male',
  'Vindemiatrix': 'female',
  'Sadachbia': 'male',
  'Sadaltager': 'male',
  'Sulafat': 'female',
};

class _GeminiTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: kGeminiFlashLiteTtsModel, name: 'Gemini 3.8 Flash-Lite TTS'),
    (id: kGeminiFlashTtsModel, name: 'Gemini 3.8 Flash TTS'),
  ];

  static final List<CloudTtsVoice> _voices = [
    for (final voice in _geminiVoiceGenders.entries)
      (
        id: voice.key,
        name: voice.key,
        languages: _geminiLanguages,
        gender: voice.value,
      ),
  ];

  @override
  String get templateId => kGeminiTemplateId;

  @override
  String get origin => kGeminiTtsOrigin;

  @override
  int get maxCharacters => kGeminiTtsMaxCharacters;

  @override
  String get defaultModel => kGeminiFlashLiteTtsModel;

  @override
  String get defaultVoice => kGeminiDefaultVoice;

  @override
  List<CloudTtsModel> get models => _models;

  @override
  bool get listsAccountVoices => false;

  @override
  bool get requiresCompleteHttpFrame => false;

  @override
  bool offers({required String model, String? voice}) =>
      _models.any((offered) => offered.id == model) &&
      (voice == null || _voices.any((offered) => offered.id == voice));

  @override
  bool acceptsLanguage({required String voice, required String text}) => true;

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async => _voices;

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: '/v1beta/models',
    headers: {kGeminiTtsApiKeyHeader: apiKey},
  );

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) => CloudTtsRequestSpec(
    path: kGeminiTtsPath,
    headers: {
      'content-type': 'application/json',
      kGeminiTtsApiKeyHeader: apiKey,
    },
    body: {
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
    },
  );

  @override
  CloudTtsDecoder decoder() => _GeminiSseDecoder();
}

/// Decodes the Gemini `v1beta/interactions` SSE stream: `step.delta` audio
/// deltas carry base64 `audio/l16` PCM, `interaction.completed` is the
/// provider's own end, and `error` refuses the sentence.
class _GeminiSseDecoder implements CloudTtsDecoder {
  final List<int> _pending = <int>[];
  final StringBuffer _data = StringBuffer();
  bool _ended = false;

  @override
  List<Uint8List> add(List<int> bytes) {
    final sound = <Uint8List>[];
    for (final byte in bytes) {
      if (byte != 0x0a) {
        _pending.add(byte);
        continue;
      }
      final line = utf8.decode(_pending);
      _line(
        line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
        sound,
      );
      _pending.clear();
    }
    return sound;
  }

  @override
  void close() {
    // EOF does not dispatch an SSE frame that lacked its blank delimiter.
    if (!_ended) {
      throw const TtsException(
        'failed',
        'voice answer ended before completion',
      );
    }
  }

  void _line(String line, List<Uint8List> sound) {
    if (line.startsWith('data:')) {
      _data.writeln(line.substring(5));
    } else if (line.isEmpty && _data.isNotEmpty) {
      _dispatch(sound);
    }
  }

  void _dispatch(List<Uint8List> sound) {
    final payload = _data.toString();
    _data.clear();
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      throw const TtsException('failed', 'unreadable voice answer');
    }
    if (decoded is! Map) {
      throw const TtsException('failed', 'unreadable voice answer');
    }
    final event = Map<String, dynamic>.from(decoded);
    switch (event['event_type']) {
      case 'error':
        throw const TtsException('failed', 'voice provider refused the answer');
      case 'interaction.completed':
        final interaction = event['interaction'];
        final status = interaction is Map ? interaction['status'] : null;
        if (status != 'completed') {
          throw const TtsException('failed', 'voice answer did not complete');
        }
        _ended = true;
      case 'step.delta':
        final delta = event['delta'];
        if (delta is! Map || delta['type'] != 'audio') return;
        final mimeType = delta['mime_type'];
        if (mimeType != 'audio/l16') {
          // WAV and other containers are refused, never read as raw PCM.
          throw const TtsException('failed', 'unsupported voice answer format');
        }
        final data = delta['data'];
        if (data is! String || data.isEmpty) return;
        final Uint8List pcm;
        try {
          pcm = base64Decode(data);
        } on FormatException {
          throw const TtsException('failed', 'unreadable voice answer');
        }
        if (pcm.isNotEmpty) sound.add(pcm);
    }
  }
}
