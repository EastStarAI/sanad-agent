import 'provider_instance_dto.dart';

/// Decoded `provider.ability.result` reply (Plan 746a).
///
/// A refusal carries `error_code` and changes nothing; a success carries the
/// new ability state, whether chat was left unassigned, and the refreshed
/// instance projection.
class ProviderAbilitySetResultDto {
  final String? errorCode;
  final String? error;
  final bool enabled;
  final bool chatUnassigned;
  final ProviderInstanceDto? instance;

  const ProviderAbilitySetResultDto({
    this.errorCode,
    this.error,
    this.enabled = false,
    this.chatUnassigned = false,
    this.instance,
  });

  bool get isRefused => errorCode != null;

  factory ProviderAbilitySetResultDto.fromJson(Map<String, dynamic> json) {
    final instance = json['instance'];
    return ProviderAbilitySetResultDto(
      errorCode: json['error_code']?.toString(),
      error: json['error']?.toString(),
      enabled: json['enabled'] == true,
      chatUnassigned: json['chat_unassigned'] == true,
      instance: instance is Map
          ? ProviderInstanceDto.fromJson(Map<String, dynamic>.from(instance))
          : null,
    );
  }
}
