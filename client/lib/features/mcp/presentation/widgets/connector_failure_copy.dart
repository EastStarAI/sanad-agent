import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Localized wording for the bounded connector flow failures.
///
/// Every code the daemon or OAuth flow can return maps to one short message;
/// an unknown code keeps a generic fallback instead of leaking its raw value.
extension ConnectorFailureCopy on AppLocalizations {
  String connectFailureMessage(String? code) => switch (code) {
    'timeout' => mcpServerTimedOut,
    'connector_not_found' => connectorsErrorNotFound,
    'connector_client_required' => connectorsErrorClientRequired,
    'connector_client_invalid' => connectorsErrorClientInvalid,
    'connector_client_secret_required' => connectorsErrorClientSecretRequired,
    'connector_registration_unavailable' =>
      connectorsErrorRegistrationUnavailable,
    'connector_redirect_mismatch' => connectorsErrorRedirectMismatch,
    'connector_scope_denied' => connectorsErrorScopeDenied,
    'connector_authorization_expired' => connectorsErrorAuthorizationExpired,
    'connector_authorization_revoked' => connectorsErrorAuthorizationRevoked,
    'connector_authorization_missing' => connectorsErrorAuthorizationMissing,
    'connector_authorization_unavailable' =>
      connectorsErrorAuthorizationUnavailable,
    'connector_scope_required' => connectorsErrorScopeRequired,
    _ => connectorsConnectFailed,
  };

  /// Localized wording for one custom-server inspection or form error code.
  String inspectionFailureMessage(String? code) => switch (code) {
    'timeout' => mcpServerTimedOut,
    'secret_argument_required' => mcpSecretArgumentRequired,
    'secret_flag_value_required' => mcpSecretFlagValueRequired,
    'connector_authorization_unavailable' =>
      connectorsErrorAuthorizationUnavailable,
    _ => mcpConnectionFailed,
  };

  /// Localized label for a daemon-reported inspection `auth_state`.
  String mcpAuthStateLabel(String? state) => switch (state) {
    'not_required' => mcpAuthStateNotRequired,
    'approved' => mcpAuthStateApproved,
    'authorization_required' => mcpAuthStateAuthorizationRequired,
    'error' => mcpAuthStateError,
    _ => mcpUnknown,
  };

  /// Localized label for a custom-server authentication method.
  String mcpAuthTypeLabel(McpAuthType type) => switch (type) {
    McpAuthType.none => mcpAuthTypeNone,
    McpAuthType.bearer => mcpAuthTypeBearer,
    McpAuthType.oauth => mcpAuthTypeOAuth,
    McpAuthType.customHeaders => mcpAuthTypeCustomHeaders,
  };

  /// Localized label for a custom-server transport type.
  String mcpTransportLabel(McpTransportType? transport) => switch (transport) {
    McpTransportType.auto => mcpAutoDetect,
    McpTransportType.streamableHttp => mcpTransportStreamableHttp,
    McpTransportType.sse => mcpTransportSse,
    McpTransportType.stdio => mcpTransportStdio,
    null => mcpUnknown,
  };

  /// Localized label for an in-form OAuth flow status.
  String mcpOAuthStatusLabel(McpOAuthStatus status) => switch (status) {
    McpOAuthStatus.pending => mcpOAuthStatusPending,
    McpOAuthStatus.authorizationRequired => mcpAuthStateAuthorizationRequired,
    McpOAuthStatus.approved => mcpAuthStateApproved,
    McpOAuthStatus.error => mcpAuthStateError,
    McpOAuthStatus.cancelled => mcpOAuthStatusCancelled,
    McpOAuthStatus.expired => mcpOAuthStatusExpired,
  };

  /// The localized meaning of one bounded flow failure.
  String authorizationFailureMessage(String? code) => switch (code) {
    'scope_denied' => connectorsErrorScopeDenied,
    'redirect_mismatch' => connectorsErrorRedirectMismatch,
    'flow_expired' => connectorsErrorAuthorizationExpired,
    'authorization_revoked' => connectorsErrorAuthorizationRevoked,
    'registration_unavailable' => connectorsErrorRegistrationUnavailable,
    'invalid_client' => connectorsErrorClientInvalid,
    _ => connectorsConnectFailed,
  };

  String revokeFailureMessage(String? code) => switch (code) {
    'connector_authorization_missing' => connectorsErrorAuthorizationMissing,
    _ => connectorsRevokeFailed,
  };
}
