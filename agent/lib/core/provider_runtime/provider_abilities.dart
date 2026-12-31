/// Plan 746: the one closed vocabulary for provider abilities, places and
/// model input kinds. Ability and place literals live only here.
library;

/// What a model does for Sanad (Plan 746 Terms).
///
/// A name is not a promise: [executable] states whether Sanad ships an
/// execution path for it today. Realtime and decisions are named so the
/// vocabulary is stable; neither has an execution path.
enum ProviderAbility {
  chat('chat'),
  decisions('decisions'),
  transcription('transcription'),
  readAloud('read_aloud'),
  search('search'),
  imageGeneration('image_generation'),
  videoGeneration('video_generation'),
  realtime('realtime');

  const ProviderAbility(this.wireName);

  /// The protocol token for this ability.
  final String wireName;

  /// Whether Sanad ships an execution path for this ability on the provider
  /// wire today. Only chat executes in phase 1; a later task flips its own.
  bool get executable => this == ProviderAbility.chat;

  /// Whether the ability is listed apart from chat and never offered as chat.
  bool get listedApartFromChat =>
      this == ProviderAbility.decisions || this == ProviderAbility.realtime;

  static ProviderAbility? tryParse(String raw) {
    final trimmed = raw.trim();
    for (final ability in ProviderAbility.values) {
      if (ability.wireName == trimmed) return ability;
    }
    return null;
  }

  /// The declared catalog `type` of one model entry: the cached
  /// `model_metadata.type` when the entry carries metadata, else its own
  /// `type`. Live OpenCode Go entries carry `chat`, `decision` or `embedding`.
  static String? catalogTypeOf(Map<String, dynamic> entry) {
    final metadata = entry['model_metadata'];
    final source = metadata is Map ? metadata : entry;
    final type = source['type'];
    if (type is String) {
      final token = type.trim().toLowerCase();
      if (token.isNotEmpty) return token;
    }
    return null;
  }

  /// Classifies one account/catalog model entry (D5: the declaration, never a
  /// model name). A declared decision type is `decisions`; an entry with no
  /// type stays chat; a non-chat type Sanad has no ability for (`embedding`)
  /// returns null so it is never offered as chat. Data only: no execution path
  /// is created here.
  static ProviderAbility? classifyModelEntry(Map<String, dynamic> entry) {
    final type = catalogTypeOf(entry);
    if (type == null) return ProviderAbility.chat;
    if (_decisionCatalogTypes.contains(type)) return ProviderAbility.decisions;
    if (_nonChatCatalogTypes.contains(type)) return null;
    return ProviderAbility.chat;
  }

  /// Whether one cached/catalog model entry belongs in a chat list (picker
  /// projection, model.snapshot, default and fallback choice, CLI list).
  ///
  /// [keepModel] is the model the instance default or a conversation already
  /// uses: it keeps working even when its declared type is not chat.
  static bool isChatModelEntry(Object? raw, {String? keepModel}) {
    if (raw is! Map) return true;
    final entry = Map<String, dynamic>.from(raw);
    final id = (entry['value'] ?? entry['id'] ?? entry['name'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (keepModel != null &&
        id.isNotEmpty &&
        id == keepModel.trim().toLowerCase()) {
      return true;
    }
    return classifyModelEntry(entry) == ProviderAbility.chat;
  }

  static const Set<String> _decisionCatalogTypes = {'decision', 'decisions'};
  static const Set<String> _nonChatCatalogTypes = {'embedding'};
}

/// Where a model runs (Plan 746 Terms).
enum ProviderPlace {
  insideSanad('inside_sanad'),
  local('local'),
  cloud('cloud');

  const ProviderPlace(this.wireName);

  final String wireName;

  static ProviderPlace? tryParse(String raw) {
    final trimmed = raw.trim();
    for (final place in ProviderPlace.values) {
      if (place.wireName == trimmed) return place;
    }
    return null;
  }
}

/// What a model accepts as input (Plan 746 Terms). Carried as data only: the
/// resolver and its precedence belong to 746e.
enum ProviderInputKind {
  image('image'),
  pdf('pdf'),
  audio('audio'),
  video('video');

  const ProviderInputKind(this.wireName);

  final String wireName;

  static ProviderInputKind? tryParse(String raw) {
    final trimmed = raw.trim();
    for (final kind in ProviderInputKind.values) {
      if (kind.wireName == trimmed) return kind;
    }
    return null;
  }
}

/// One ability a curated template declares, with the wire it is bound to when
/// the template speaks that wire today.
class ProviderAbilityDeclaration {
  final ProviderAbility ability;

  /// The wire binding for this ability, or null while its own task has not
  /// shipped a wire. Chat is bound to the template's present `apiMode`.
  final String? wire;

  const ProviderAbilityDeclaration(this.ability, {this.wire});

  Map<String, dynamic> toMap() => {
    'ability': ability.wireName,
    if (wire != null) 'wire': wire,
    'executable': ability.executable,
  };
}

/// The single decision of which ability a request names.
///
/// A command without an ability is served as chat. An unknown ability is a
/// typed refusal, never a silent fallback.
ProviderAbility resolveRequestedAbility(Object? raw) {
  if (raw == null) return ProviderAbility.chat;
  final text = raw.toString().trim();
  if (text.isEmpty) return ProviderAbility.chat;
  final parsed = ProviderAbility.tryParse(text);
  if (parsed == null) {
    throw ProviderAbilityException(
      code: 'unknown_ability',
      message: 'Unknown provider ability: $text',
    );
  }
  return parsed;
}

/// Typed refusal for ability state that cannot be served or stored.
class ProviderAbilityException implements Exception {
  final String code;
  final String message;

  const ProviderAbilityException({required this.code, required this.message});

  Map<String, dynamic> toMap() => {'error_code': code, 'error': message};

  @override
  String toString() => 'ProviderAbilityException($code): $message';
}
