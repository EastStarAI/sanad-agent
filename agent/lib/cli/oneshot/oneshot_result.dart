/// Represents the structured outcome of a one-shot execution turn.
class OneshotResult {
  final int exitCode;
  final String text;
  final List<Map<String, dynamic>> toolExecutions;
  final Map<String, dynamic>? usage;
  final String? model;
  final String? provider;

  /// Configured provider instance that dispatched the turn, beside the
  /// adapter label in [provider].
  final String? providerInstanceId;
  final String sessionId;
  final String? error;

  /// Stable machine-readable reason for [error], when the failure has one.
  ///
  /// Endpoint resolution reports its own codes (`home_runtime_missing`,
  /// `home_runtime_foreign`, `home_runtime_stale`, `home_runtime_unhealthy`,
  /// `home_identity_mismatch`, `token_not_found`, `token_permissions`,
  /// `token_bound_to_other_home`, …), so a consumer can branch on the code
  /// instead of parsing English prose. Absent when no code applies.
  final String? errorCode;

  const OneshotResult({
    required this.exitCode,
    required this.text,
    this.toolExecutions = const [],
    this.usage,
    this.model,
    this.provider,
    this.providerInstanceId,
    required this.sessionId,
    this.error,
    this.errorCode,
  });

  bool get isSuccess => exitCode == 0;

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'text': text,
    'tool_executions': toolExecutions,
    'exit_code': exitCode,
    if (usage != null) 'usage': usage,
    if (model != null) 'model': model,
    if (provider != null) 'provider': provider,
    if (providerInstanceId != null) 'provider_instance_id': providerInstanceId,
    if (error != null) 'error': error,
    if (errorCode != null) 'error_code': errorCode,
  };
}
