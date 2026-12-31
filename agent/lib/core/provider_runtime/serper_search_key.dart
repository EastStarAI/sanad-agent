import 'dart:convert';

import '../../engine/adapters/provider_registry.dart';
import '../config.dart';
import '../sanad_home/sanad_home_bootstrap.dart';
import 'env_file_service.dart';
import 'provider_credential_service.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_instance_service.dart';
import 'provider_protocol_constants.dart';
import 'secret_store.dart';

export 'provider_protocol_constants.dart'
    show serperLegacyApiKeyName, serperSearchTemplateId;

/// Durable state of the one-time carry of the legacy Serper key.
enum SerperCarryPhase {
  /// The carry has not finished: never tried, or waiting for the vault.
  none,

  /// The carry owns one draft connection identified by [SerperCarryState.instanceId].
  pending,

  /// The carry finished; the legacy `.env` key is no longer read.
  done,

  /// The user removed the key; the legacy `.env` key is never read again.
  removed,
}

class SerperCarryState {
  const SerperCarryState(this.phase, this.instanceId, {this.credentialRevision});

  const SerperCarryState.none() : this(SerperCarryPhase.none, null);

  final SerperCarryPhase phase;
  final String? instanceId;

  /// Baseline credential revision of the pending carry connection, so a user
  /// edit to its credential wins over the carry across a restart.
  final int? credentialRevision;

  bool get isFinished =>
      phase == SerperCarryPhase.done || phase == SerperCarryPhase.removed;
}

/// Owner-only Home file holding only the carry phase and connection id (never
/// a secret).
class SerperCarryStateStore {
  const SerperCarryStateStore();

  static const String markerFileName = 'serper_key_carry.json';

  SerperCarryState read() {
    try {
      if (!SanadHomeBootstrap.exists(markerFileName)) {
        return const SerperCarryState.none();
      }
      final decoded = jsonDecode(
        utf8.decode(SanadHomeBootstrap.readSecret(markerFileName)),
      );
      if (decoded is! Map) return const SerperCarryState.none();
      final rawState = decoded['state']?.toString();
      final id = decoded['instance_id']?.toString();
      final revision = (decoded['credential_revision'] as num?)?.toInt();
      switch (rawState) {
        case 'pending':
          if (id == null || id.isEmpty) return const SerperCarryState.none();
          return SerperCarryState(
            SerperCarryPhase.pending,
            id,
            credentialRevision: revision,
          );
        case 'done':
          return SerperCarryState(SerperCarryPhase.done, id);
        case 'removed':
          return SerperCarryState(SerperCarryPhase.removed, id);
        case 'none':
          return const SerperCarryState.none();
        default:
          // Round-1 marker compatibility: {"completed": true, "instance_id": id}.
          if (decoded['completed'] == true) {
            return SerperCarryState(SerperCarryPhase.done, id);
          }
          return const SerperCarryState.none();
      }
    } on Object {
      return const SerperCarryState.none();
    }
  }

  Future<void> write(SerperCarryState state) {
    final payload = <String, Object?>{
      'state': switch (state.phase) {
        SerperCarryPhase.none => 'none',
        SerperCarryPhase.pending => 'pending',
        SerperCarryPhase.done => 'done',
        SerperCarryPhase.removed => 'removed',
      },
      if (state.instanceId != null) 'instance_id': state.instanceId,
      if (state.phase == SerperCarryPhase.pending &&
          state.credentialRevision != null)
        'credential_revision': state.credentialRevision,
    };
    return SanadHomeBootstrap.writeConfig(
      markerFileName,
      jsonEncode(payload),
    );
  }
}

/// Where the one effective Serper key comes from.
enum SerperKeySource {
  /// A nonempty process environment override; never copied into a connection.
  processOverride,

  /// The stored credential of the one user-owned Serper connection.
  connection,

  /// The legacy `.env` key, only while the carry is not finished.
  legacyEnv,

  /// No usable key.
  none,
}

class SerperKeyResolution {
  const SerperKeyResolution({
    required this.key,
    required this.source,
    this.connectionId,
  });

  const SerperKeyResolution.none()
    : key = '',
      source = SerperKeySource.none,
      connectionId = null;

  final String key;
  final SerperKeySource source;

  /// The user-owned connection whose credential supplied [key], if any.
  final String? connectionId;

  bool get isUsable => key.isNotEmpty;

  bool get isManagedExternally => source == SerperKeySource.processOverride;
}

/// Plan 746d G1: the one owner answering "which Serper key is in use".
///
/// Dispatch, the provider page (`has_key`), the legacy device-settings contract
/// and the one-time carry all ask this owner. Its table, in order:
/// 1. A nonempty process override `SERPER_API_KEY` is used and never copied.
/// 2. Else the one user-owned Serper connection with a stored key.
/// 3. Else, only while the carry is not finished, the legacy `.env` key.
/// 4. After a finished carry or any user removal, no key at all.
///
/// A pending carry connection is never shown to the user and is never taken
/// for theirs.
class SerperCredentialOwner {
  SerperCredentialOwner({
    required Config config,
    required EnvFileService envFile,
    required ProviderInstanceRepository repository,
    required SecretStore secrets,
    required ProviderInstanceService instances,
    required ProviderCredentialService credentials,
    SerperCarryStateStore stateStore = const SerperCarryStateStore(),
  }) : _config = config,
       _envFile = envFile,
       _repository = repository,
       _secrets = secrets,
       _instances = instances,
       _credentials = credentials,
       _stateStore = stateStore;

  final Config _config;
  final EnvFileService _envFile;
  final ProviderInstanceRepository _repository;
  final SecretStore _secrets;
  final ProviderInstanceService _instances;
  final ProviderCredentialService _credentials;
  final SerperCarryStateStore _stateStore;

  Config get config => _config;
  EnvFileService get envFile => _envFile;
  ProviderInstanceRepository get repository => _repository;
  SecretStore get secrets => _secrets;
  ProviderInstanceService get instances => _instances;
  ProviderCredentialService get credentials => _credentials;
  SerperCarryStateStore get stateStore => _stateStore;

  SerperCarryState get carryState => _stateStore.read();

  /// Whether [instanceId] is the hidden, not-yet-finished carry connection.
  bool isHiddenCarryInstance(String instanceId) {
    final state = carryState;
    return state.phase == SerperCarryPhase.pending &&
        state.instanceId == instanceId;
  }

  /// Every stored Serper row, including a pending carry connection.
  List<ProviderInstance> allConnections() => _repository
      .findAll()
      .where((instance) => instance.templateId == serperSearchTemplateId)
      .toList(growable: false);

  /// The user-owned Serper connection (never a pending carry connection).
  List<ProviderInstance> userConnections([SerperCarryState? state]) {
    final current = state ?? carryState;
    final pendingId = current.phase == SerperCarryPhase.pending
        ? current.instanceId
        : null;
    return allConnections()
        .where((instance) => instance.id != pendingId)
        .toList(growable: false);
  }

  /// The single Serper row the user settings edits act on: the pending carry
  /// connection first, otherwise the user-owned connection.
  ProviderInstance? currentConnection([SerperCarryState? state]) {
    final current = state ?? carryState;
    if (current.phase == SerperCarryPhase.pending &&
        current.instanceId != null) {
      final pending = _repository.findById(current.instanceId!);
      if (pending != null) return pending;
    }
    final users = userConnections(current);
    return users.isEmpty ? null : users.first;
  }

  /// The effective key and where it comes from. See the class table.
  SerperKeyResolution resolve() {
    if (_config.isProcessManaged(serperLegacyApiKeyName)) {
      final override = _config.getEnvVar(serperLegacyApiKeyName).trim();
      if (override.isNotEmpty) {
        return SerperKeyResolution(
          key: override,
          source: SerperKeySource.processOverride,
        );
      }
    }
    final state = carryState;
    for (final connection in userConnections(state)) {
      final key = _secrets.read(connection.id)?.apiKey?.trim() ?? '';
      if (key.isNotEmpty) {
        return SerperKeyResolution(
          key: key,
          source: SerperKeySource.connection,
          connectionId: connection.id,
        );
      }
    }
    if (state.phase == SerperCarryPhase.none ||
        state.phase == SerperCarryPhase.pending) {
      final legacy = _envFile.get(serperLegacyApiKeyName).trim();
      if (legacy.isNotEmpty) {
        return SerperKeyResolution(
          key: legacy,
          source: SerperKeySource.legacyEnv,
        );
      }
    }
    return const SerperKeyResolution.none();
  }

  String get effectiveKey => resolve().key;

  bool get configured => resolve().isUsable;

  /// Legacy Device Overview Web Search card edit (`serper_api_key`): sets the
  /// key on the same single connection (creating it when absent) or clears it.
  Future<void> applyLegacyKeySetting(String rawValue) async {
    final key = rawValue.trim();
    if (key.isEmpty) {
      await clearLegacyKey();
      return;
    }
    await setLegacyKey(key);
  }

  Future<void> setLegacyKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await clearLegacyKey();
      return;
    }
    var connection = currentConnection();
    if (connection == null) {
      final profile = ProviderRegistry.findByNameOrAlias(
        serperSearchTemplateId,
      );
      if (profile == null) {
        throw StateError('The Serper template is not registered.');
      }
      connection = _instances.create(
        templateId: serperSearchTemplateId,
        displayName: _instances.suggestName(profile),
        authMethod: ProviderAuthMethod.apiKey,
      );
    }
    await _credentials.applyApiKeyEdit(
      connection.id,
      action: CredentialAction.replace,
      newApiKey: trimmed,
    );
    final stored = _secrets.read(connection.id)?.apiKey?.trim() ?? '';
    if (stored != trimmed) {
      throw StateError('The stored Serper credential did not read back.');
    }
    _instances.applyConnectionOutcome(
      connection.id,
      null,
      credentialConfigured: true,
    );
    await _stateStore.write(
      SerperCarryState(SerperCarryPhase.done, connection.id),
    );
  }

  Future<void> clearLegacyKey() async {
    final state = carryState;
    final connection = currentConnection(state);
    if (connection == null) {
      await _stateStore.write(
        const SerperCarryState(SerperCarryPhase.removed, null),
      );
      return;
    }
    final isPendingCarry =
        state.phase == SerperCarryPhase.pending &&
        state.instanceId == connection.id;
    await _credentials.applyApiKeyEdit(
      connection.id,
      action: CredentialAction.remove,
    );
    if (isPendingCarry) {
      await _credentials.deleteSecret(connection.id);
      _instances.delete(connection.id);
      await _stateStore.write(
        const SerperCarryState(SerperCarryPhase.removed, null),
      );
      return;
    }
    _instances.reconcileStatus(connection.id, credentialConfigured: false);
    await _stateStore.write(
      SerperCarryState(SerperCarryPhase.removed, connection.id),
    );
  }
}
