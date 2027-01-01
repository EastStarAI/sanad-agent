/// What a cloud dictation source reads from the provider runtime: one stored
/// connection and its credential, behind a small lookup seam.
library;

import '../../core/provider_runtime/provider_instance_repository.dart';
import '../../core/provider_runtime/provider_protocol_constants.dart';
import '../../core/provider_runtime/secret_store.dart';

/// The facts dictation needs about one stored provider connection.
///
/// Never carries a credential: the API key is read separately, at request time.
class CloudProviderRecord {
  const CloudProviderRecord({
    required this.id,
    required this.templateId,
    required this.displayName,
    this.baseUrl,
  });

  /// Provider instance UUID that owns the credential.
  final String id;

  /// Template id of the connection (for example `groq`).
  final String templateId;

  /// Display name the connection was given.
  final String displayName;

  /// Explicit base URL stored on the connection, when it has one.
  final String? baseUrl;
}

/// Resolves the stored provider connection and its API key for a cloud source.
abstract class CloudProviderDirectory {
  /// The connection, or null when it no longer exists.
  CloudProviderRecord? find(String providerId);

  /// The stored API key for [providerId], or null when none is stored.
  String? apiKey(String providerId);
}

/// A directory that also knows a credential is invalid from local state.
abstract class CloudProviderSignInState {
  bool signInInvalid(String providerId);
}

/// Production directory: provider instance rows plus the [SecretStore] keyed by
/// instance UUID (Plan 29 §7.4-7.5).
class ProviderRuntimeCloudDirectory
    implements CloudProviderDirectory, CloudProviderSignInState {
  ProviderRuntimeCloudDirectory(this._instances, this._secrets);

  final ProviderInstanceRepository _instances;
  final SecretStore _secrets;

  @override
  CloudProviderRecord? find(String providerId) {
    final instance = _instances.findById(providerId);
    if (instance == null) return null;
    return CloudProviderRecord(
      id: instance.id,
      templateId: instance.templateId,
      displayName: instance.displayName,
      baseUrl: instance.baseUrl,
    );
  }

  @override
  String? apiKey(String providerId) {
    final key = _secrets.read(providerId)?.apiKey?.trim();
    return key == null || key.isEmpty ? null : key;
  }

  @override
  bool signInInvalid(String providerId) {
    if (_instances.findById(providerId)?.status == InstanceStatus.needsAuth) {
      return true;
    }
    final record = _secrets.read(providerId);
    return record != null &&
        (record.status == 'relogin_required' ||
            record.status == 'expired' ||
            (record.isOAuth && record.isExpired));
  }
}
