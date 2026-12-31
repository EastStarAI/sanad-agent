/// The cloud voice provider bindings this build offers to read-aloud.
///
/// One binding is a small object that describes one provider: the pinned
/// HTTPS origin, one POST request for one sentence (path, query, all headers,
/// JSON body) and how to decode its answer bytes to 24 kHz mono 16-bit
/// little-endian PCM, plus a default model and voice, the models and voices it
/// offers, and the largest text one request carries. The engine keeps the
/// single owner of POST, cancel, redirect, size and time limits; a further
/// provider is one more binding here, never a new engine.
///
/// Gemini speech generation, official pages read 2027-01-01:
/// https://ai.google.dev/gemini-api/docs/speech-generation and the
/// Interactions API schema https://ai.google.dev/api/interactions
/// (`InteractionSseEvent`: `step.delta` with an `audio` delta carrying base64
/// `data` and `mime_type` `audio/l16`; `interaction.completed` ends the
/// answer; `error` refuses it). The offline fixture
/// `agent/test/tts/fixtures/gemini_sse_stream.txt` holds that shape; no live
/// request was made. The language table lists Egyptian Arabic for both
/// `gemini-3.8-flash-tts` and `gemini-3.8-flash-lite-tts`; the prebuilt voice
/// table states no gender.
library;

import 'dart:convert';
import 'dart:typed_data';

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

/// One POST on the binding's pinned origin: relative [path], [query], every
/// [header] (the credential included) and the JSON [body].
class CloudTtsRequestSpec {
  const CloudTtsRequestSpec({
    required this.path,
    this.query = const {},
    required this.headers,
    required this.body,
  });

  final String path;
  final Map<String, String> query;
  final Map<String, String> headers;
  final Map<String, dynamic> body;
}

/// Decodes the answer bytes of one request to 24 kHz mono 16-bit PCM.
abstract class CloudTtsDecoder {
  /// Feeds answer bytes in arrival order; returns the PCM decoded so far.
  /// Throws [TtsException] on a refused or unreadable answer.
  List<Uint8List> add(List<int> bytes);

  /// The answer reached its end. Throws [TtsException] unless the provider
  /// finished it.
  void close();
}

/// One provider bound to the cloud read-aloud engine.
abstract class CloudTtsBinding {
  /// Template id of the stored provider connection this binding serves.
  String get templateId;

  /// Pinned HTTPS origin (`scheme`, `host` and optional `port` only).
  String get origin;

  /// Largest text one request may carry, in UTF-16 code units.
  int get maxCharacters;

  String get defaultModel;
  String get defaultVoice;
  List<CloudTtsModel> get models;
  List<CloudTtsVoice> get voices;

  /// Whether this binding offers [model] and, if supplied, [voice].
  bool offers({required String model, String? voice});

  /// The one request for one sentence; [apiKey] goes only in a header.
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  });

  /// A fresh decoder for one answer.
  CloudTtsDecoder decoder();
}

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
final CloudTtsBinding kGeminiTts = _GeminiTtsBinding();

/// Every binding this build offers.
final List<CloudTtsBinding> kBoundCloudTts = [kGeminiTts];

/// The binding for [templateId], or null when this build binds no such
/// provider; a choice is checked further with [CloudTtsBinding.offers].
CloudTtsBinding? boundCloudTtsBinding(String templateId) {
  for (final binding in kBoundCloudTts) {
    if (binding.templateId == templateId) return binding;
  }
  return null;
}

class _GeminiTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: kGeminiFlashLiteTtsModel, name: 'Gemini 3.8 Flash-Lite TTS'),
    (id: kGeminiFlashTtsModel, name: 'Gemini 3.8 Flash TTS'),
  ];

  static final List<CloudTtsVoice> _voices = [
    for (final name in _geminiVoiceNames)
      (id: name, name: name, languages: _geminiLanguages, gender: null),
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
  List<CloudTtsVoice> get voices => _voices;

  @override
  bool offers({required String model, String? voice}) =>
      _models.any((offered) => offered.id == model) &&
      (voice == null || _voices.any((offered) => offered.id == voice));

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
      _line(utf8.decode(_pending, allowMalformed: true).trim(), sound);
      _pending.clear();
    }
    return sound;
  }

  @override
  void close() {
    if (_pending.isNotEmpty) {
      final sound = <Uint8List>[];
      _line(utf8.decode(_pending, allowMalformed: true).trim(), sound);
      _pending.clear();
      _dispatch(sound);
    }
    if (!_ended) {
      throw const TtsException(
        'failed',
        'voice answer ended before completion',
      );
    }
  }

  void _line(String line, List<Uint8List> sound) {
    if (line.startsWith('data:')) {
      _data.write(line.substring(5).trim());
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
        if (status is String && status != 'completed') {
          throw const TtsException('failed', 'voice answer did not complete');
        }
        _ended = true;
      case 'step.delta':
        final delta = event['delta'];
        if (delta is! Map || delta['type'] != 'audio') return;
        final mimeType = delta['mime_type'];
        if (mimeType != null && mimeType != 'audio/l16') {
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
