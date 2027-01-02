/// The read-aloud voice catalogue one Agent states for one device, parsed
/// from `read_aloud.options_result` and `read_aloud.voices_result`.
library;

/// One voice a provider offers: its wire id and name, and the gender and
/// language only when the source states them.
class ReadAloudVoice {
  const ReadAloudVoice({
    required this.id,
    required this.name,
    this.gender,
    this.language,
    this.languages = const [],
  });

  final String id;
  final String name;

  /// Provider-stated gender (`male`/`female`, `masculine`/`feminine`); null
  /// when the source states none.
  final String? gender;

  /// Provider-stated language or accent token, when the wire carries one.
  final String? language;

  /// Every provider-stated language token (tags such as `ar-SA`/`en-us` and
  /// names such as `Egyptian`), as the Agent binding lists them; empty when
  /// the source states none (or an older Agent sent only [language]).
  final List<String> languages;
}

/// The sample language (`ar` or `en`) for [voice] in an app whose language
/// is [appLanguage]: the app language when the voice lists it (or lists no
/// language at all), otherwise whichever of `ar`/`en` the voice lists.
///
/// Provider tokens arrive as tags (`ar`, `ar-SA`, `ar-EG`, `en-us`) and as
/// names (`Egyptian`, `egyptian-arabic`, `Arabic`): an Arabic token matches
/// the Agent's own reading (exact/`ar-`/`ar_` prefix or an `arabic`/
/// `egypt` name), an English one likewise. A voice listing neither keeps
/// the app language, as before.
String readAloudSampleLanguage(String appLanguage, ReadAloudVoice voice) {
  final app = appLanguage == 'ar' ? 'ar' : 'en';
  var arabic = false;
  var english = false;
  for (final raw in [
    ...voice.languages,
    if (voice.language case final token?) token,
  ]) {
    final token = raw.trim().toLowerCase();
    if (token == 'ar' ||
        token.startsWith('ar-') ||
        token.startsWith('ar_') ||
        token.contains('arabic') ||
        token.contains('egypt')) {
      arabic = true;
    }
    if (token == 'en' || token.startsWith('en-') || token.startsWith('en_') || token.contains('english')) {
      english = true;
    }
  }
  if (app == 'ar' && arabic) return 'ar';
  if (app == 'en' && english) return 'en';
  if (arabic) return 'ar';
  if (english) return 'en';
  return app;
}

class ReadAloudModel {
  const ReadAloudModel({required this.id, required this.name, this.voiceCount});

  final String id;
  final String name;

  /// This model's own voice count, or null when the Agent states none
  /// (an older Agent, or a provider whose voices come from the account).
  final int? voiceCount;
}

/// One live install snapshot of the local voice package, as the Agent
/// states it in `local_models[0].install` and in package progress ticks.
class ReadAloudInstall {
  const ReadAloudInstall({
    required this.receivedBytes,
    required this.totalBytes,
    this.phase,
  });

  final int receivedBytes;
  final int totalBytes;

  /// `downloading`, `verifying`, `extracting` or `activating`, when stated.
  final String? phase;

  double? get progress => totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// Parses one install snapshot map; null when it states no totals.
ReadAloudInstall? parseReadAloudInstall(Object? raw) {
  if (raw is! Map) return null;
  final received = raw['received_bytes'];
  final total = raw['total_bytes'];
  if (received is! int || total is! int) return null;
  return ReadAloudInstall(
    receivedBytes: received,
    totalBytes: total,
    phase: _text(raw['phase']),
  );
}

/// The built-in Sanad (local) read-aloud package as the Agent states it.
class ReadAloudLocal {
  const ReadAloudLocal({
    required this.installed,
    this.downloadBytes,
    this.installedBytes,
    this.install,
    required this.models,
    required this.voices,
    this.defaultVoice,
  });

  final bool installed;
  final int? downloadBytes;
  final int? installedBytes;

  /// The running install snapshot, when the Agent states one.
  final ReadAloudInstall? install;
  final List<ReadAloudModel> models;
  final List<ReadAloudVoice> voices;
  final String? defaultVoice;
}

/// One connected cloud provider with a voice binding.
class ReadAloudProvider {
  const ReadAloudProvider({
    required this.id,
    required this.name,
    required this.models,
    this.voiceCount,
    this.defaultModel,
    this.defaultVoice,
  });

  final String id;
  final String name;
  final List<ReadAloudModel> models;

  /// Distinct voice ids across the fixed catalog, or null when the provider
  /// lists its voices from the account.
  final int? voiceCount;
  final String? defaultModel;
  final String? defaultVoice;
}

class ReadAloudCatalogue {
  const ReadAloudCatalogue({this.local, this.providers = const []});

  final ReadAloudLocal? local;
  final List<ReadAloudProvider> providers;

  bool get isEmpty => local == null && providers.isEmpty;
}

String? _text(Object? raw) {
  final value = raw is String ? raw.trim() : '';
  return value.isEmpty ? null : value;
}

String? _languageOf(Map raw) {
  final direct = _text(raw['language']);
  if (direct != null) return direct;
  final languages = raw['languages'];
  if (languages is List) {
    for (final entry in languages) {
      final tag = _text(entry);
      if (tag != null) return tag;
    }
  }
  return null;
}

List<String> _languagesOf(Map raw) {
  final languages = raw['languages'];
  final tokens = <String>[
    if (languages is List)
      for (final entry in languages)
        if (_text(entry) case final tag?) tag,
  ];
  if (tokens.isNotEmpty) return tokens;
  final direct = _text(raw['language']);
  return direct == null ? const [] : [direct];
}

List<ReadAloudModel> _modelsOf(Object? raw) => [
  if (raw is List)
    for (final entry in raw)
      if (entry is Map && _text(entry['id']) != null)
        ReadAloudModel(
          id: _text(entry['id'])!,
          name: _text(entry['name']) ?? _text(entry['id'])!,
          voiceCount: entry['voice_count'] is int ? entry['voice_count'] as int : null,
        ),
];

/// Parses one `read_aloud.voices_result` voice list.
List<ReadAloudVoice> parseReadAloudVoices(Object? raw) => [
  if (raw is List)
    for (final entry in raw)
      if (entry is Map && _text(entry['id']) != null)
        ReadAloudVoice(
          id: _text(entry['id'])!,
          name: _text(entry['name']) ?? _text(entry['id'])!,
          gender: _text(entry['gender']),
          language: _languageOf(entry),
          languages: _languagesOf(entry),
        ),
];

/// Parses one `read_aloud.options_result` payload.
ReadAloudCatalogue parseReadAloudCatalogue(Map<String, dynamic> payload) {
  ReadAloudLocal? local;
  final locals = payload['local_models'];
  if (locals is List && locals.firstOrNull is Map) {
    final row = Map<String, dynamic>.from(locals.first as Map);
    final id = _text(row['id']) ?? 'eghelper';
    local = ReadAloudLocal(
      installed: row['installed'] == true,
      downloadBytes: row['download_bytes'] is int ? row['download_bytes'] as int : null,
      installedBytes: row['installed_bytes'] is int ? row['installed_bytes'] as int : null,
      install: parseReadAloudInstall(row['install']),
      models: [ReadAloudModel(id: id, name: _text(row['name']) ?? id)],
      voices: parseReadAloudVoices(row['voices']),
      defaultVoice: _text(row['default_voice']),
    );
  }
  final providers = <ReadAloudProvider>[];
  final rawProviders = payload['providers'];
  if (rawProviders is List) {
    for (final entry in rawProviders) {
      if (entry is! Map) continue;
      final row = Map<String, dynamic>.from(entry);
      final id = _text(row['provider_id']);
      if (id == null) continue;
      providers.add(
        ReadAloudProvider(
          id: id,
          name: _text(row['name']) ?? id,
          models: _modelsOf(row['models']),
          voiceCount: row['voice_count'] is int ? row['voice_count'] as int : null,
          defaultModel: _text(row['default_model']),
          defaultVoice: _text(row['default_voice']),
        ),
      );
    }
  }
  return ReadAloudCatalogue(local: local, providers: providers);
}
