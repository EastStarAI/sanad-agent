/// Parsed response of `provider.setup_status` and `provider.runtime_check`.
///
/// `configured` (setup data exists) is separated from `runtime_ready`
/// (credentials + model resolvable) per Plan 19.
class ProviderReadinessDto {
  final bool hasProvider;
  final bool runtimeReady;
  final String? activeProvider;
  final String? activeModel;
  final String? reason;

  /// Whether this Agent applies `provider.instance.set_default` with an
  /// optional `default_model` atomically, advertised as
  /// `supports_atomic_chat_default`. Absent (false) on older Agents, whose
  /// handler would silently ignore the model field and commit only the
  /// provider: callers must treat false as "write nothing".
  final bool supportsAtomicChatDefault;

  const ProviderReadinessDto({
    required this.hasProvider,
    required this.runtimeReady,
    this.activeProvider,
    this.activeModel,
    this.reason,
    this.supportsAtomicChatDefault = false,
  });

  factory ProviderReadinessDto.fromJson(Map<String, dynamic> json) {
    return ProviderReadinessDto(
      hasProvider: (json['has_provider'] as bool?) ?? false,
      runtimeReady: (json['runtime_ready'] as bool?) ?? false,
      activeProvider: json['active_provider']?.toString(),
      activeModel: json['active_model']?.toString(),
      reason: json['reason']?.toString(),
      supportsAtomicChatDefault: json['supports_atomic_chat_default'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'has_provider': hasProvider,
    'runtime_ready': runtimeReady,
    if (activeProvider != null) 'active_provider': activeProvider,
    if (activeModel != null) 'active_model': activeModel,
    if (reason != null) 'reason': reason,
    'supports_atomic_chat_default': supportsAtomicChatDefault,
  };
}
