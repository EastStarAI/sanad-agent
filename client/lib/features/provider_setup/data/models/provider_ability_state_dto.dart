/// Plan 746a: the provider ability wire decoded on the Client.
///
/// The Agent sends ability data additively. An older Agent sends none, so an
/// empty [ProviderAbilityStateDto] list is the chat-only surface and the Client
/// disables ability writes it cannot make.
library;

/// One per-ability state an Agent sends on an instance or snapshot row.
class ProviderAbilityStateDto {
  final String ability;
  final bool enabled;
  final String? defaultModel;
  final bool isDefault;
  final bool executable;
  final String? wire;

  const ProviderAbilityStateDto({
    required this.ability,
    this.enabled = true,
    this.defaultModel,
    this.isDefault = false,
    this.executable = false,
    this.wire,
  });

  factory ProviderAbilityStateDto.fromJson(Map<String, dynamic> json) =>
      ProviderAbilityStateDto(
        ability: (json['ability'] ?? '').toString(),
        enabled: (json['enabled'] as bool?) ?? true,
        defaultModel: json['default_model']?.toString(),
        isDefault: (json['is_default'] as bool?) ?? false,
        executable: (json['executable'] as bool?) ?? false,
        wire: json['wire']?.toString(),
      );

  Map<String, dynamic> toJson() => {
    'ability': ability,
    'enabled': enabled,
    'default_model': defaultModel,
    'is_default': isDefault,
    'executable': executable,
    if (wire != null) 'wire': wire,
  };
}

/// One ability a curated template declares, with its wire binding when known.
class ProviderAbilityDeclarationDto {
  final String ability;
  final String? wire;
  final bool executable;

  const ProviderAbilityDeclarationDto({
    required this.ability,
    this.wire,
    this.executable = false,
  });

  factory ProviderAbilityDeclarationDto.fromJson(Map<String, dynamic> json) =>
      ProviderAbilityDeclarationDto(
        ability: (json['ability'] ?? '').toString(),
        wire: json['wire']?.toString(),
        executable: (json['executable'] as bool?) ?? false,
      );

  Map<String, dynamic> toJson() => {
    'ability': ability,
    if (wire != null) 'wire': wire,
    'executable': executable,
  };
}

/// Decodes an agent `abilities` list, tolerating an absent or malformed value
/// as the older-Agent chat-only answer.
List<T> parseProviderAbilities<T>(
  Object? raw,
  T Function(Map<String, dynamic>) decode,
) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((entry) => decode(Map<String, dynamic>.from(entry)))
      .toList(growable: false);
}
