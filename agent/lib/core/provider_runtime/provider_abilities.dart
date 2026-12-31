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
  /// is created here. This generic rule is main's for every provider;
  /// OpenCode Zen's stricter offers live in [mayOfferZenForChat] (round 2).
  static ProviderAbility? classifyModelEntry(Map<String, dynamic> entry) {
    final type = catalogTypeOf(entry);
    if (type == null) return ProviderAbility.chat;
    if (_decisionCatalogTypes.contains(type)) return ProviderAbility.decisions;
    if (_nonChatCatalogTypes.contains(type)) return null;
    return ProviderAbility.chat;
  }

  /// The one shared "may be offered for chat" rule every surface uses before
  /// it lists or recommends a chat model: `model.snapshot`, `sanad models`,
  /// CLI setup recommendation and list, and the REPL `/model list`.
  ///
  /// Only an entry declared `chat`, or one with no declared catalog type, may
  /// be offered; decision and embedding entries never are, and there is no
  /// in-use exemption. The rule never erases or refuses a saved route: a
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
    if (type != null && _nonChatCatalogTypes.contains(type)) {
      return 'an embedding model';
    }
    return 'not a chat model';
  }

  /// The one Zen-only chat eligibility rule (task 1301 round 2, review
  /// 1305). Every surface offering an OpenCode Zen model applies this
  /// instead of [mayOfferForChat]: the entry must declare type `chat` (or
  /// be a built-in preset row, whose presets are chat-completions models by
  /// construction), declare a wire family Sanad routes, and not be a
  /// free-tier model — OpenCode documents that free-tier chat models are
  /// closed to outside programs (HTTP 403 for other harnesses); in the
  /// catalogs they are the ids carrying the `-free` suffix. Responses and
  /// Messages families additionally require [hasWireEvidence] for that
  /// model and family: the same models.dev catalog evidence dispatch
  /// reads, so a cold catalog offers neither. A missing predicate is no
  /// evidence. Data only; a saved Zen route is never refused by this rule.
  static bool mayOfferZenForChat(
    Object? raw, {
    Set<String> presetModelIds = const {},
    bool Function(String modelId, String wireFamily)? hasWireEvidence,
  }) {
    if (raw is! Map) return false;
    final entry = Map<String, dynamic>.from(raw);
    final source = _catalogSourceOf(entry);
    final id = _zenEntryModelId(entry, source);
    if (id == null || id.isEmpty) return false;
    if (id.toLowerCase().endsWith('-free')) return false;
    final families = _declaredWireFamilies(source);
    final type = catalogTypeOf(entry);
    if (type == null) {
      final presets = {
        for (final preset in presetModelIds) preset.trim().toLowerCase(),
      };
      return presets.contains(id.toLowerCase()) &&
          (families.isEmpty || families.contains('chat-completions'));
    }
    if (type != 'chat') return false;
    final wired = families.intersection(_offeredWireFamilies);
    if (wired.isEmpty) return false;
    if (wired.contains('chat-completions')) return true;
    return wired.any(
      (family) => hasWireEvidence?.call(id, family) ?? false,
    );
  }

  static String? _zenEntryModelId(
    Map<String, dynamic> entry,
    Map<String, dynamic> source,
  ) {
    for (final candidate in [
      entry['value'],
      entry['id'],
      source['id'],
      entry['name'],
    ]) {
      if (candidate is String && candidate.trim().isNotEmpty) {
        return candidate.trim();
      }
    }
    return null;
  }

  static Set<String> _declaredWireFamilies(Map<String, dynamic> source) {
    final recommended = source['recommended_api'];
    if (recommended is String && recommended.trim().isNotEmpty) {
      return {recommended.trim().toLowerCase()};
    }
    final api = source['api'];
    if (api is Map && api.isNotEmpty) {
      return {
        for (final family in api.keys)
          if (family is String) family.trim().toLowerCase(),
      };
    }
    return const {};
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
