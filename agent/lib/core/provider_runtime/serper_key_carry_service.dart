import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../engine/adapters/provider_registry.dart';
import 'provider_instance.dart';
import 'provider_protocol_constants.dart';
import 'serper_search_key.dart';

/// What one carry attempt did.
enum SerperKeyCarryOutcome {
  /// The legacy key now lives in the one Serper connection, verified.
  carried,

  /// The carry was already finished, or a keyed connection already owns it.
  alreadyComplete,

  /// The Home has no legacy key, so the keyless default stays in effect.
  nothingToCarry,

  /// A nonempty process environment override owns the key; nothing is copied.
  externallyManaged,

  /// The carry failed; the previous key path stays in effect and a later
  /// start resumes the same pending connection.
  failed,
}

/// Plan 746d G1: moves the existing `.env` `SERPER_API_KEY` once into a Serper
/// provider connection whose credential lives in the secret owner.
///
/// The carry has a durable state (`none`, `pending` with the connection id,
/// `done`, `removed`). A restart at any boundary resumes the same connection
/// and never creates a second one; the pending connection is hidden from the
/// user and never taken for theirs. The stored credential is read back before
/// the carry is marked done, the legacy `.env` value stays for an older Agent,
/// and a failed carry keeps the previous key path working.
class SerperKeyCarryService {
  SerperKeyCarryService({required SerperCredentialOwner owner}) : _owner = owner;

  /// Home marker recording the durable carry state (never a secret).
  static const String markerFileName = SerperCarryStateStore.markerFileName;

  final _logger = Logger('SerperKeyCarry');
  final SerperCredentialOwner _owner;

  Future<SerperKeyCarryOutcome> run() async {
    try {
      return await _run();
    } on Object catch (error) {
      _logFailure('Serper key carry failed', error);
      return SerperKeyCarryOutcome.failed;
    }
  }

  Future<SerperKeyCarryOutcome> _run() async {
    final state = _owner.carryState;
    if (state.phase == SerperCarryPhase.done ||
        state.phase == SerperCarryPhase.removed) {
      return SerperKeyCarryOutcome.alreadyComplete;
    }
    if (_owner.config.isProcessManaged(serperLegacyApiKeyName)) {
      return SerperKeyCarryOutcome.externallyManaged;
    }
    final userConnections = _owner.userConnections(state);
    if (state.phase == SerperCarryPhase.pending) {
      final pendingId = state.instanceId!;
      if (userConnections.isNotEmpty) {
        // An edit by the user wins over the carry: their connection stays and
        // the hidden draft is reclaimed.
        await _abandonPending(pendingId);
        final keyed = _firstKeyed(userConnections);
        if (keyed != null) {
          await _owner.stateStore.write(
            SerperCarryState(SerperCarryPhase.done, keyed.id),
          );
          return SerperKeyCarryOutcome.alreadyComplete;
        }
        await _owner.stateStore.write(const SerperCarryState.none());
        _logger.warning(
          'Serper key carry skipped: the user connection has no stored key; '
          'the existing search key path stays in use.',
        );
        return SerperKeyCarryOutcome.failed;
      }
      return _resumePending(state);
    }

    // State none: never finished, or a previous attempt left no marker.
    if (userConnections.isNotEmpty) {
      final keyed = _firstKeyed(userConnections);
      if (keyed != null) {
        await _owner.stateStore.write(
          SerperCarryState(SerperCarryPhase.done, keyed.id),
        );
        return SerperKeyCarryOutcome.alreadyComplete;
      }
      _logger.warning(
        'Serper key carry skipped: an existing Serper connection has no '
        'stored key; the existing search key path stays in use.',
      );
      return SerperKeyCarryOutcome.failed;
    }
    final legacyKey = _owner.envFile.get(serperLegacyApiKeyName).trim();
    if (legacyKey.isEmpty) {
      return SerperKeyCarryOutcome.nothingToCarry;
    }
    return _startCarry(legacyKey);
  }

  Future<SerperKeyCarryOutcome> _startCarry(String legacyKey) async {
    final owner = _owner;
    final id = const Uuid().v4();
    try {
      await owner.stateStore.write(
        SerperCarryState(
          SerperCarryPhase.pending,
          id,
          credentialRevision: 1,
        ),
      );
    } on Object catch (error) {
      _logFailure('Serper key carry state could not be written', error);
      return SerperKeyCarryOutcome.failed;
    }
    try {
      owner.instances.create(
        templateId: serperSearchTemplateId,
        displayName: _suggestName(),
        authMethod: ProviderAuthMethod.apiKey,
        id: id,
      );
    } on Object catch (error) {
      _logFailure('Serper key carry connection could not be created', error);
      return SerperKeyCarryOutcome.failed;
    }
    return _writeKeyForPending(
      id: id,
      legacyKey: legacyKey,
      baselineRevision: 1,
    );
  }

  Future<SerperKeyCarryOutcome> _resumePending(SerperCarryState state) async {
    final owner = _owner;
    final id = state.instanceId!;
    var row = owner.repository.findById(id);
    if (row == null) {
      try {
        row = owner.instances.create(
          templateId: serperSearchTemplateId,
          displayName: _suggestName(),
          authMethod: ProviderAuthMethod.apiKey,
          id: id,
        );
      } on Object catch (error) {
        _logFailure(
          'Serper key carry pending connection could not be restored',
          error,
        );
        return SerperKeyCarryOutcome.failed;
      }
    }
    final stored = owner.secrets.read(id)?.apiKey?.trim() ?? '';
    if (stored.isNotEmpty) {
      // The credential was already stored before the interruption; finish the
      // same connection without writing a second copy.
      owner.instances.applyConnectionOutcome(
        id,
        null,
        credentialConfigured: true,
      );
      await owner.stateStore.write(SerperCarryState(SerperCarryPhase.done, id));
      _logger.info('Completed the pending Serper key carry.');
      return SerperKeyCarryOutcome.carried;
    }
    final baseline = state.credentialRevision ?? row.credentialRevision;
    if (row.credentialRevision != baseline) {
      // The user edited the connection's credential while the carry waited:
      // their edit wins and the legacy key is never read again.
      await _abandonPending(id);
      await owner.stateStore.write(
        const SerperCarryState(SerperCarryPhase.removed, null),
      );
      return SerperKeyCarryOutcome.alreadyComplete;
    }
    final legacyKey = owner.envFile.get(serperLegacyApiKeyName).trim();
    if (legacyKey.isEmpty) {
      await _abandonPending(id);
      await owner.stateStore.write(const SerperCarryState.none());
      return SerperKeyCarryOutcome.nothingToCarry;
    }
    return _writeKeyForPending(
      id: id,
      legacyKey: legacyKey,
      baselineRevision: baseline,
    );
  }

  Future<SerperKeyCarryOutcome> _writeKeyForPending({
    required String id,
    required String legacyKey,
    required int baselineRevision,
  }) async {
    final owner = _owner;
    try {
      await owner.credentials.applyApiKeyEdit(
        id,
        action: CredentialAction.replace,
        newApiKey: legacyKey,
      );
      // Remember our own revision bump before verifying the read-back, so a
      // restart never mistakes this carry write for a user edit.
      final afterWrite = owner.repository.findById(id)?.credentialRevision;
      if (afterWrite != null && afterWrite != baselineRevision) {
        try {
          await owner.stateStore.write(
            SerperCarryState(
              SerperCarryPhase.pending,
              id,
              credentialRevision: afterWrite,
            ),
          );
        } on Object catch (error) {
          _logFailure('Serper key carry state could not be updated', error);
        }
      }
      final stored = owner.secrets.read(id)?.apiKey?.trim() ?? '';
      if (stored != legacyKey) {
        throw StateError('The stored Serper credential did not read back.');
      }
      owner.instances.applyConnectionOutcome(
        id,
        null,
        credentialConfigured: true,
      );
    } on Object catch (error) {
      _logFailure('Serper key carry credential write failed', error);
      return SerperKeyCarryOutcome.failed;
    }
    await owner.stateStore.write(SerperCarryState(SerperCarryPhase.done, id));
    _logger.info('Carried the Serper key into a Serper connection.');
    return SerperKeyCarryOutcome.carried;
  }

  ProviderInstance? _firstKeyed(List<ProviderInstance> connections) {
    for (final connection in connections) {
      final key = _owner.secrets.read(connection.id)?.apiKey?.trim() ?? '';
      if (key.isNotEmpty) return connection;
    }
    return null;
  }

  String _suggestName() {
    final profile = ProviderRegistry.findByNameOrAlias(serperSearchTemplateId);
    if (profile == null) {
      throw StateError('The Serper template is not registered.');
    }
    return _owner.instances.suggestName(profile);
  }

  Future<void> _abandonPending(String id) async {
    try {
      await _owner.credentials.deleteSecret(id);
    } on Object catch (error) {
      _logFailure('Serper key carry secret could not be removed', error);
    }
    try {
      _owner.instances.delete(id);
    } on Object catch (error) {
      _logFailure('Serper key carry draft could not be removed', error);
    }
  }

  /// Errors are logged by type only: an error object can carry secret text.
  void _logFailure(String message, Object error) {
    _logger.warning('$message (${error.runtimeType}); the previous search key '
        'path stays in use.');
  }
}
