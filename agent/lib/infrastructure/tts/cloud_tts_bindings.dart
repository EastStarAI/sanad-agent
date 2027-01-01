/// The cloud voice provider bindings this build offers to read-aloud.
///
/// One binding is a small object that describes one provider: the pinned
/// HTTPS origin, one POST request for one sentence (path, query, all headers,
/// JSON body) and how to decode its answer bytes to 24 kHz mono 16-bit
/// little-endian PCM, plus a default model and voice, the models it offers,
/// its voices, and the largest text one request carries. The engine keeps the
/// single owner of POST, cancel, redirect, size and time limits.
///
/// This file owns the interface, the registry, and the shared bound-GET and
/// raw-PCM helpers. Each provider wire lives in its own part file —
/// `gemini_tts_binding.dart`, `elevenlabs_tts_binding.dart`,
/// `cartesia_tts_binding.dart`, `openrouter_tts_binding.dart`,
/// `groq_tts_binding.dart` and `deepgram_tts_binding.dart` — so adding a
/// provider does not reopen the other implementations. Official pages were
/// read 2027-01-01; no live or paid request was made.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../stt/cloud_batch_transport.dart' show denyCloudRedirects;
import '../stt/cloud_transcription_bindings.dart'
    show kDeepgramTemplateId, kGroqTemplateId;
import 'tts_engine.dart';

part 'gemini_tts_binding.dart';
part 'elevenlabs_tts_binding.dart';
part 'cartesia_tts_binding.dart';
part 'groq_tts_binding.dart';
part 'deepgram_tts_binding.dart';
part 'openrouter_tts_binding.dart';

/// One model a binding offers.
typedef CloudTtsModel = ({String id, String name});

/// One voice a binding offers. [gender] stays null unless the official page
/// states it. [languages] carries the provider-stated language and accent
/// tokens (for example `ar`, `Egyptian`, `ar-EG`, `egyptian-arabic`).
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
    this.answerContentType,
  });

  final String path;
  final Map<String, String> query;
  final Map<String, String> headers;
  final Map<String, dynamic> body;

  /// The documented media type of a successful answer; when set, an answer of
  /// any other type fails before a byte is emitted and never reports done.
  final String? answerContentType;
}

/// One GET on the binding's pinned origin, used for the key check and the
/// account voice list.
class CloudTtsGetSpec {
  const CloudTtsGetSpec({
    required this.path,
    this.query = const {},
    required this.headers,
  });

  final String path;
  final Map<String, String> query;
  final Map<String, String> headers;
}

/// Status and bytes of one bound GET answer.
class CloudTtsGetAnswer {
  const CloudTtsGetAnswer(this.statusCode, this.bytes);

  final int statusCode;
  final List<int> bytes;
}

/// Performs one bound GET; faked in tests.
typedef CloudTtsGet =
    Future<CloudTtsGetAnswer> Function(Uri uri, Map<String, String> headers);

/// Bounds of one bound GET (key check or account voice list).
const Duration kCloudTtsGetDeadline = Duration(seconds: 10);
const int kMaxCloudTtsGetBytes = 1024 * 1024;

/// Short in-memory life of one account voice list.
const Duration kCloudTtsVoiceCacheTtl = Duration(minutes: 5);

/// Largest number of voices one list call returns and one request asks for.
const int kCloudTtsVoiceListCap = 100;

/// Production bound GET: pinned origin, key only in a header, redirects
/// refused, one wall-clock deadline from open through the last byte, and an
/// answer bounded in bytes. On the deadline the HTTP client is closed at once.
/// The thrown text never carries a header value.
Future<CloudTtsGetAnswer> httpCloudTtsGet(
  Uri uri,
  Map<String, String> headers, {
  Duration deadline = kCloudTtsGetDeadline,
}) async {
  final client = HttpClient();
  try {
    return await _readCloudTtsGet(client, uri, headers).timeout(
      deadline,
      onTimeout: () {
        client.close(force: true);
        throw const TtsException('failed', 'voice list request timed out');
      },
    );
  } on TtsException {
    rethrow;
  } on Object {
    throw const TtsException('failed', 'voice list request failed');
  } finally {
    client.close(force: true);
  }
}

Future<CloudTtsGetAnswer> _readCloudTtsGet(
  HttpClient client,
  Uri uri,
  Map<String, String> headers,
) async {
  final request = await client.getUrl(uri);
  denyCloudRedirects(request);
  headers.forEach(request.headers.set);
  final response = await request.close();
  final body = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (body.length + chunk.length > kMaxCloudTtsGetBytes) {
      throw const TtsException('failed', 'voice list answer too large');
    }
    body.add(chunk);
  }
  return CloudTtsGetAnswer(response.statusCode, body.takeBytes());
}

/// The one URI of [path] on a pinned HTTPS [origin]; a path or query that
/// could leave that origin is refused.
Uri pinnedCloudTtsUri(String origin, String path, Map<String, String> query) {
  final originUri = Uri.tryParse(origin);
  if (originUri == null ||
      originUri.scheme != 'https' ||
      originUri.host.isEmpty ||
      originUri.path.isNotEmpty ||
      originUri.hasQuery ||
      originUri.hasFragment) {
    throw const TtsException('failed', 'voice origin is not pinned https');
  }
  if (!path.startsWith('/') || path.startsWith('//') || path.contains('://')) {
    throw const TtsException('failed', 'voice path is not origin-relative');
  }
  return originUri.replace(
    path: path,
    queryParameters: query.isEmpty ? null : query,
  );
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

  /// Whether this binding offers [model] and, if supplied, [voice]. A voice
  /// list kept on the provider account is proven before the paid request by
  /// [voices]; this synchronous check covers the model and the voice shape.
  bool offers({required String model, String? voice});

  /// Whether [voices] lives on the provider account or in a public list and
  /// must be asked before a sentence is sent; a fixed catalog (Gemini)
  /// proceeds synchronously.
  bool get listsAccountVoices => false;

  /// Whether a successful answer must carry complete HTTP framing: the
  /// Content-Length reached or the chunked encoding ended. A close-delimited
  /// raw PCM answer is ambiguous and refused.
  bool get requiresCompleteHttpFrame => false;

  /// The voices this binding offers. A fixed catalog answers at once; an
  /// account or public list performs one bounded GET, cached in memory for
  /// [kCloudTtsVoiceCacheTtl], with Arabic first and Egyptian before other
  /// Arabic. [providerId] is the cache identity and [model] names the model
  /// whose voices a provider keeps per model; [get] and [now] are test seams.
  /// Never called at setup or readiness.
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  });

  /// Whether the binding can admit [text] for [voice] before dispatch.
  bool acceptsLanguage({required String voice, required String text});

  /// One cheap authenticated GET that proves [apiKey] without a paid request.
  CloudTtsGetSpec keyCheckRequest({required String apiKey});

  /// One request for a sentence or part; [apiKey] goes only in a header.
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  });

  /// A fresh decoder for one answer.
  CloudTtsDecoder decoder();
}

// Script checks can rule out incompatible text without guessing among
// languages that share a script. Mixed Arabic/Japanese may contain Latin names.
final _letter = RegExp(r'\p{L}', unicode: true);
final _nonLatinLetter = RegExp(
  r'(?!\p{Script_Extensions=Latin})\p{L}',
  unicode: true,
);
final _nonArabicOrLatinLetter = RegExp(
  r'(?![\p{Script_Extensions=Arabic}\p{Script_Extensions=Latin}])\p{L}',
  unicode: true,
);
final _nonJapaneseOrLatinLetter = RegExp(
  r'(?![\p{Script_Extensions=Han}\p{Script_Extensions=Hiragana}\p{Script_Extensions=Katakana}\p{Script_Extensions=Latin}])\p{L}',
  unicode: true,
);

bool _acceptsVoiceScript(String language, String text) => switch (language) {
  'ar' =>
    !_letter.hasMatch(text) ||
        (_nonLatinLetter.hasMatch(text) &&
            !_nonArabicOrLatinLetter.hasMatch(text)),
  'ja' =>
    !_letter.hasMatch(text) ||
        (_nonLatinLetter.hasMatch(text) &&
            !_nonJapaneseOrLatinLetter.hasMatch(text)),
  _ => !_nonLatinLetter.hasMatch(text),
};

/// One voice id is a short safe token: never a path or query escape.
final RegExp _cloudVoiceIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// The Gemini binding: both 3.8 TTS models and the 30 prebuilt voices.
final CloudTtsBinding kGeminiTts = _GeminiTtsBinding();

/// The ElevenLabs binding: account voices, raw PCM 24 kHz.
final CloudTtsBinding kElevenLabsTts = _ElevenLabsTtsBinding();

/// The Cartesia binding: account voices, raw PCM 24 kHz.
final CloudTtsBinding kCartesiaTts = _CartesiaTtsBinding();

/// The OpenRouter binding: its public speech models list, raw PCM 24 kHz.
final CloudTtsBinding kOpenRouterTts = _OpenRouterTtsBinding();

/// The Groq binding: Orpheus English and Arabic (Saudi), WAV 24 kHz answers.
final CloudTtsBinding kGroqTts = _GroqTtsBinding();

/// The Deepgram binding: Aura voices, linear16 24 kHz with no container.
final CloudTtsBinding kDeepgramTts = _DeepgramTtsBinding();

/// Every binding this build offers.
final List<CloudTtsBinding> kBoundCloudTts = [
  kGeminiTts,
  kElevenLabsTts,
  kCartesiaTts,
  kOpenRouterTts,
  kGroqTts,
  kDeepgramTts,
];

/// The binding for [templateId], or null when this build binds no such
/// provider; a choice is checked further with [CloudTtsBinding.offers].
CloudTtsBinding? boundCloudTtsBinding(String templateId) {
  for (final binding in kBoundCloudTts) {
    if (binding.templateId == templateId) return binding;
  }
  return null;
}

/// The raw PCM answer of ElevenLabs, Cartesia and OpenRouter: every byte
/// arrives as PCM, the complete HTTP frame is the end (Content-Length reached
/// or chunked end), and the engine refuses an empty or odd byte count.
class _RawPcmDecoder implements CloudTtsDecoder {
  const _RawPcmDecoder();

  @override
  List<Uint8List> add(List<int> bytes) =>
      bytes.isEmpty ? const [] : [Uint8List.fromList(bytes)];

  @override
  void close() {}
}

/// One bounded, cached list GET shared by the bindings whose voices or models
/// come from a list (ElevenLabs, Cartesia, OpenRouter). When [credential] is
/// given the cache key carries its SHA-256 digest, never the raw key; expired
/// entries leave the map on every read, and overlapping misses of the same
/// key share one GET.
class _BoundListCache<T> {
  final Map<String, ({DateTime at, T value})> _entries = {};
  final Map<String, Future<T>> _pending = {};

  Future<T> read({
    required String origin,
    required String cacheKey,
    required CloudTtsGetSpec spec,
    required T Function(Object? json) parse,
    String? credential,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async {
    final clock = now ?? DateTime.now;
    final at = clock();
    final key = credential == null
        ? cacheKey
        : '$cacheKey:${sha256.convert(utf8.encode(credential))}';
    _entries.removeWhere(
      (_, entry) => !at.isBefore(entry.at.add(kCloudTtsVoiceCacheTtl)),
    );
    final cached = _entries[key];
    if (cached != null) return cached.value;
    final pending = _pending[key];
    if (pending != null) return pending;
    final future = _fetch(origin: origin, spec: spec, parse: parse, get: get);
    _pending[key] = future;
    try {
      final value = await future;
      _entries[key] = (at: clock(), value: value);
      return value;
    } finally {
      if (identical(_pending[key], future)) _pending.remove(key);
    }
  }

  Future<T> _fetch({
    required String origin,
    required CloudTtsGetSpec spec,
    required T Function(Object? json) parse,
    CloudTtsGet? get,
  }) async {
    final uri = pinnedCloudTtsUri(origin, spec.path, spec.query);
    final CloudTtsGetAnswer answer;
    try {
      answer = await (get ?? httpCloudTtsGet)(uri, spec.headers);
    } on TtsException {
      rethrow;
    } on Object {
      throw const TtsException('failed', 'voice list request failed');
    }
    if (answer.statusCode != 200) {
      final code = answer.statusCode == 429 ? 'limit' : 'failed';
      throw TtsException(
        code,
        'voice list request failed (HTTP ${answer.statusCode})',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(answer.bytes, allowMalformed: true));
    } on Object {
      throw const TtsException('failed', 'unreadable voice list');
    }
    final T parsed;
    try {
      parsed = parse(decoded);
    } on TtsException {
      rethrow;
    } on Object {
      throw const TtsException('failed', 'unreadable voice list');
    }
    return parsed;
  }
}

/// Arabic first, Egyptian before other Arabic; provider order otherwise, capped
/// at [kCloudTtsVoiceListCap].
List<CloudTtsVoice> _orderedCloudVoices(List<CloudTtsVoice> voices) {
  int rank(CloudTtsVoice voice) {
    var arabic = false;
    var egyptian = false;
    for (final raw in voice.languages) {
      final token = raw.trim().toLowerCase();
      if (token.isEmpty) continue;
      if (token.contains('egypt') || token == 'ar-eg' || token == 'ar_eg') {
        egyptian = true;
      }
      if (token == 'ar' ||
          token.startsWith('ar-') ||
          token.startsWith('ar_') ||
          token.contains('arabic')) {
        arabic = true;
      }
    }
    if (egyptian) return 0;
    if (arabic) return 1;
    return 2;
  }

  final indexed = [
    for (var index = 0; index < voices.length; index++)
      (index: index, voice: voices[index]),
  ];
  indexed.sort((a, b) {
    final byRank = rank(a.voice).compareTo(rank(b.voice));
    return byRank != 0 ? byRank : a.index.compareTo(b.index);
  });
  return List<CloudTtsVoice>.unmodifiable(
    indexed.take(kCloudTtsVoiceListCap).map((entry) => entry.voice),
  );
}
