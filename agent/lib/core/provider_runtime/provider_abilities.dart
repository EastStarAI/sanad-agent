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
  /// `type`. Live OpenCode Go entries carry `chat`, `decision` or
  /// `embedding`; live OpenCode Zen entries additionally carry `image`,
  /// `video`, `speech`, `transcription` and `realtime` (task 1301).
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
  /// type stays chat; any other declared non-chat type (`embedding`,
  /// `image`, `video`, `speech`, `transcription`, `realtime`, …) returns
  /// null so it is never offered as chat. A chat entry that declares a wire
  /// family Sanad has no adapter for (the OpenCode catalog shape:
  /// `recommended_api` / `api` families outside chat-completions, responses
  /// and messages) likewise returns null (task 1301). Data only: no
  /// execution path is created here.
  static ProviderAbility? classifyModelEntry(Map<String, dynamic> entry) {
    final type = catalogTypeOf(entry);
    if (type != null) {
      if (_decisionCatalogTypes.contains(type)) {
        return ProviderAbility.decisions;
      }
      if (type != 'chat') return null;
    }
    if (!_declaresOfferedWire(entry)) return null;
    return ProviderAbility.chat;
  }

  /// Whether [entry]'s declared wire family is one Sanad routes today:
  /// chat-completions, responses or messages. Only the OpenCode catalog
  /// shape (`recommended_api`, else the `api` family keys) declares a wire
  /// here; an entry declaring none keeps the chat offer it had before.
  static bool _declaresOfferedWire(Map<String, dynamic> entry) {
    final source = _catalogSourceOf(entry);
    final recommended = source['recommended_api'];
    if (recommended is String && recommended.trim().isNotEmpty) {
      return _offeredWireFamilies.contains(recommended.trim().toLowerCase());
    }
    final api = source['api'];
    if (api is Map && api.isNotEmpty) {
      return api.keys.any(
        (family) =>
            family is String &&
            _offeredWireFamilies.contains(family.trim().toLowerCase()),
      );
    }
    return true;
  }

  static Map<String, dynamic> _catalogSourceOf(Map<String, dynamic> entry) {
    final metadata = entry['model_metadata'];
    return metadata is Map ? Map<String, dynamic>.from(metadata) : entry;
  }

  static const Set<String> _offeredWireFamilies = {
    'chat-completions',
    'responses',
    'messages',
  };

  /// The one shared "may be offered for chat" rule every surface uses before
  /// it lists or recommends a chat model: `model.snapshot`, `sanad models`,
  /// CLI setup recommendation and list, and the REPL `/model list`.
  ///
  /// Only an entry declared `chat`, or one with no declared catalog type, may
  /// be offered (and then only on a wire family Sanad routes); decision and
  /// every other non-chat entry never are, and there is no in-use exemption. The rule never erases or refuses a saved route: a
  /// default, pinned conversation, schedule, helper or fallback that already
  /// names a non-chat model keeps resolving and running; it is only never
  /// offered as a new choice.
  static bool mayOfferForChat(Object? raw) {
    if (raw is! Map) return true;
    return classifyModelEntry(Map<String, dynamic>.from(raw)) ==
        ProviderAbility.chat;
  }

  /// What a cached non-chat entry is, for inspection output; null when the
  /// entry may be offered for chat.
  static String? nonChatKindOf(Object? raw) {
    if (raw is! Map) return null;
    final entry = Map<String, dynamic>.from(raw);
    if (classifyModelEntry(entry) == ProviderAbility.chat) return null;
    final type = catalogTypeOf(entry);
    if (type != null && _decisionCatalogTypes.contains(type)) {
      return 'a decision model';
    }
    if (type == 'embedding') {
      return 'an embedding model';
    }
    return 'not a chat model';
  }

  static const Set<String> _decisionCatalogTypes = {'decision', 'decisions'};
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
