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

  /// The carry was already finished, or the user's own key state owns it.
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
/// and a failed carry keeps the previous key path working. Every step runs
/// under [SerperCredentialOwner.runLocked]; a carry that finds a user edit, a
/// user-made Serper connection or `removed` stops and writes nothing.
class SerperKeyCarryService {
  SerperKeyCarryService({required SerperCredentialOwner owner}) : _owner = owner;

  /// Home marker recording the durable carry state (never a secret).
  static const String markerFileName = SerperCarryStateStore.markerFileName;

  final _logger = Logger('SerperKeyCarry');
  final SerperCredentialOwner _owner;

  Future<SerperKeyCarryOutcome> run() async {
    try {
      return await _owner.runLocked(_run);
    } on Object catch (error) {
      _logFailure('Serper key carry failed', error);
      return SerperKeyCarryOutcome.failed;
    }
  }

  Future<SerperKeyCarryOutcome> _run() async {
    final state = _owner.carryState;
    if (state.isFinished) {
      return SerperKeyCarryOutcome.alreadyComplete;
    }
    if (_owner.config.isProcessManaged(serperLegacyApiKeyName)) {
      return SerperKeyCarryOutcome.externallyManaged;
    }
    final userConnections = _owner.userConnections(state);
    if (userConnections.isNotEmpty) {
      // A user-made Serper connection wins; stop without writing anything.
      if (_firstKeyed(userConnections) != null) {
        return _stopForUserChange();
      }
      _logger.warning(
        'Serper key carry stopped: a user Serper connection has no stored '
        'key; the existing search key path stays in use.',
      );
      return SerperKeyCarryOutcome.failed;
    }
    if (state.phase == SerperCarryPhase.pending) {
      return _resumePending(state);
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
    // Re-read the durable state after the awaited marker write.
    final afterMarker = owner.carryState;
    if (afterMarker.phase != SerperCarryPhase.pending ||
        afterMarker.instanceId != id ||
        owner.userConnections(afterMarker).isNotEmpty) {
      return _stopForUserChange();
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
    final afterCreate = owner.carryState;
    if (afterCreate.phase != SerperCarryPhase.pending ||
        afterCreate.instanceId != id ||
        owner.userConnections(afterCreate).isNotEmpty) {
      return _stopForUserChange();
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
      final beforeCreate = owner.carryState;
      if (beforeCreate.phase != SerperCarryPhase.pending ||
          beforeCreate.instanceId != id ||
          owner.userConnections(beforeCreate).isNotEmpty) {
        return _stopForUserChange();
      }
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
      final afterCreate = owner.carryState;
      if (afterCreate.phase != SerperCarryPhase.pending ||
          afterCreate.instanceId != id ||
          owner.userConnections(afterCreate).isNotEmpty) {
        return _stopForUserChange();
      }
    }
    final legacyKey = owner.envFile.get(serperLegacyApiKeyName).trim();
    final stored = owner.secrets.read(id)?.apiKey?.trim() ?? '';
    final baseline = state.credentialRevision ?? row.credentialRevision;
    if (row.credentialRevision != baseline) {
      // A write of ours can have bumped the revision just before the marker
      // update; anything else is a user edit and the carry stops untouched.
      final ownCompletedWrite =
          stored.isNotEmpty &&
          stored == legacyKey &&
          row.credentialRevision == baseline + 1;
      if (!ownCompletedWrite) {
        return _stopForUserChange();
      }
    }
    if (stored.isNotEmpty) {
      if (legacyKey.isNotEmpty && stored != legacyKey) {
        return _stopForUserChange();
      }
      final current = owner.carryState;
      if (current.phase != SerperCarryPhase.pending ||
          current.instanceId != id ||
          owner.userConnections(current).isNotEmpty) {
        return _stopForUserChange();
      }
      owner.instances.applyConnectionOutcome(
        id,
        null,
        credentialConfigured: true,
      );
      await owner.stateStore.write(SerperCarryState(SerperCarryPhase.done, id));
      final doneState = owner.carryState;
      if (doneState.phase != SerperCarryPhase.done ||
          doneState.instanceId != id) {
        return SerperKeyCarryOutcome.alreadyComplete;
      }
      _logger.info('Completed the pending Serper key carry.');
      return SerperKeyCarryOutcome.carried;
    }
    if (legacyKey.isEmpty) {
      await _abandonPending(id);
      final stateAfter = owner.carryState;
      if (stateAfter.phase == SerperCarryPhase.pending &&
          stateAfter.instanceId == id &&
          owner.userConnections(stateAfter).isEmpty) {
        await owner.stateStore.write(const SerperCarryState.none());
      }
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
    var state = owner.carryState;
    if (state.phase != SerperCarryPhase.pending ||
        state.instanceId != id ||
        owner.userConnections(state).isNotEmpty) {
      return _stopForUserChange();
    }
    final rowBefore = owner.repository.findById(id);
    if (rowBefore == null ||
        rowBefore.credentialRevision != baselineRevision) {
      return _stopForUserChange();
    }
    try {
      await owner.credentials.applyApiKeyEdit(
        id,
        action: CredentialAction.replace,
        newApiKey: legacyKey,
      );
    } on Object catch (error) {
      _logFailure('Serper key carry credential write failed', error);
      return SerperKeyCarryOutcome.failed;
    }
    // Re-read state, row and user connections after the awaited vault write.
    state = owner.carryState;
    if (state.phase != SerperCarryPhase.pending ||
        state.instanceId != id ||
        owner.userConnections(state).isNotEmpty) {
      return _stopForUserChange();
    }
    final expectedRevision = baselineRevision + 1;
    final rowAfter = owner.repository.findById(id);
    if (rowAfter == null ||
        rowAfter.credentialRevision != expectedRevision) {
      return _stopForUserChange();
    }
    // Remember our own revision bump before verifying the read-back, so a
    // restart never mistakes this carry write for a user edit.
    try {
      await owner.stateStore.write(
        SerperCarryState(
          SerperCarryPhase.pending,
          id,
          credentialRevision: expectedRevision,
        ),
      );
    } on Object catch (error) {
      _logFailure('Serper key carry state could not be updated', error);
    }
    // Re-read durable state after the awaited marker update.
    state = owner.carryState;
    if (state.phase != SerperCarryPhase.pending ||
        state.instanceId != id ||
        owner.userConnections(state).isNotEmpty) {
      return _stopForUserChange();
    }
    final rowLatest = owner.repository.findById(id);
    if (rowLatest == null ||
        rowLatest.credentialRevision != expectedRevision) {
      return _stopForUserChange();
    }
    final stored = owner.secrets.read(id)?.apiKey?.trim() ?? '';
    if (stored != legacyKey) {
      _logFailure(
        'Serper key carry credential write failed',
        StateError('The stored Serper credential did not read back.'),
      );
      return SerperKeyCarryOutcome.failed;
    }
    owner.instances.applyConnectionOutcome(
      id,
      null,
      credentialConfigured: true,
    );
    await owner.stateStore.write(SerperCarryState(SerperCarryPhase.done, id));
    final doneState = owner.carryState;
    if (doneState.phase != SerperCarryPhase.done ||
        doneState.instanceId != id) {
      return SerperKeyCarryOutcome.alreadyComplete;
    }
    _logger.info('Carried the Serper key into a Serper connection.');
    return SerperKeyCarryOutcome.carried;
  }

  SerperKeyCarryOutcome _stopForUserChange() {
    _logger.info('Serper key carry stopped: user changes own the Serper key.');
    return SerperKeyCarryOutcome.alreadyComplete;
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
    final stateAfter = _owner.carryState;
    if (stateAfter.phase != SerperCarryPhase.pending ||
        stateAfter.instanceId != id ||
        _owner.userConnections(stateAfter).isNotEmpty) {
      return;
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
