import 'dart:async';

import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_set_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';

/// Socket-backed implementation of [ProviderSetupClient].
class ProviderSetupClientImpl extends ProviderSetupClient {
  ProviderSetupClientImpl({
    required DeviceConnectionCoordinator connectionCoordinator,
    DeviceCommandClient? commandClient,
  }) : _connectionCoordinator = connectionCoordinator,
       _commandClient = commandClient ?? DeviceCommandClient(connectionCoordinator: connectionCoordinator);

  final DeviceConnectionCoordinator _connectionCoordinator;
  final DeviceCommandClient _commandClient;

  @override
  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent}) => _readiness(isRuntimeCheck: false, agent: agent);

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) => _readiness(isRuntimeCheck: true, agent: agent);

  Future<ProviderReadinessDto> _readiness({
    required bool isRuntimeCheck,
    required DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: isRuntimeCheck ? 'provider.runtime_check' : 'provider.setup_status',
      payload: const {},
      expectedEvent: 'provider_readiness_result',
      agent: agent,
    );
    return ProviderReadinessDto.fromJson(payload);
  }

  @override
  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.auth.start',
      payload: {
        'provider_id': providerId,
        if (providerInstanceId != null) 'provider_instance_id': providerInstanceId,
        if (templateId != null) 'template_id': templateId,
        if (authMethod != null) 'auth_method': authMethod,
      },
      expectedEvent: 'provider_auth_started',
      agent: agent,
    );
    return AuthSessionDto.fromJson(payload);
  }

  @override
  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.auth.poll',
      payload: {'session_id': sessionId},
      expectedEvent: 'provider_auth_polled',
      agent: agent,
    );
    return AuthPollDto.fromJson(payload);
  }

  @override
  Future<AuthPollDto> authSubmit({
    required String sessionId,
    required String code,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.auth.submit',
      payload: {'session_id': sessionId, 'code': code},
      expectedEvent: 'provider_auth_polled',
      agent: agent,
    );
    return AuthPollDto.fromJson(payload);
  }

  @override
  Future<void> authCancel({
    required String sessionId,
    DeviceConfig? agent,
  }) async {
    await _request(
      command: 'provider.auth.cancel',
      payload: {'session_id': sessionId},
      expectedEvent: 'provider_auth_cancelled',
      agent: agent,
    );
  }

  @override
  Future<String> authStatus({
    required String providerId,
    String? providerInstanceId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.auth.status',
      payload: {
        'provider_id': providerId,
        if (providerInstanceId != null) 'provider_instance_id': providerInstanceId,
      },
      expectedEvent: 'provider_auth_status_result',
      agent: agent,
    );
    return (payload['status'] ?? 'missing').toString();
  }

  @override
  Future<List<ModelOptionsDto>> modelOptions({
    String? providerId,
    bool fetchLive = false,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'model.options',
      payload: {
        if (providerId != null) 'provider_id': providerId,
        'fetch_live': fetchLive,
      },
      expectedEvent: 'model_options_result',
      agent: agent,
      timeout: const Duration(seconds: 20),
    );
    final list =
        (payload['options'] as List?)?.map((e) => ModelOptionsDto.fromJson(e as Map<String, dynamic>)).toList() ??
        const <ModelOptionsDto>[];
    return list;
  }

  // ── Plan 29 Multi-Instance Commands ────────────────────────────────────

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async {
    final payload = await _request(
      command: 'provider.templates.list',
      payload: const {},
      expectedEvent: 'provider.templates.result',
      agent: agent,
    );
    final list =
        (payload['templates'] as List?)?.map((e) => ProviderTemplateDto.fromJson(e as Map<String, dynamic>)).toList() ??
        const <ProviderTemplateDto>[];
    return list;
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    final payload = await _request(
      command: 'provider.instances.list',
      payload: const {},
      expectedEvent: 'provider.instances.result',
      agent: agent,
    );
    final list =
        (payload['instances'] as List?)?.map((e) => ProviderInstanceDto.fromJson(e as Map<String, dynamic>)).toList() ??
        const <ProviderInstanceDto>[];
    return list;
  }

  @override
  Future<ProviderInstanceDto> createInstance({
    required String templateId,
    required String displayName,
    required String authMethod,
    String? protocol,
    String? baseUrl,
    String? defaultModel,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    bool isDefault = false,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.instance.create',
      payload: {
        'template_id': templateId,
        'display_name': displayName,
        'auth_method': authMethod,
        if (protocol != null) 'protocol': protocol,
        if (baseUrl != null) 'base_url': baseUrl,
        if (defaultModel != null) 'default_model': defaultModel,
        if (requestsPerMinute != null) 'requests_per_minute': requestsPerMinute,
        if (allowAutoFailover != null) 'allow_auto_failover': allowAutoFailover,
        'is_default': isDefault,
        if (abilities != null)
          'abilities': [
            for (final entry in abilities.entries)
              {'ability': entry.key, 'enabled': entry.value},
          ],
      },
      expectedEvent: 'provider.instance.created',
      agent: agent,
    );
    final error = payload['error']?.toString();
    if (error != null && error.isNotEmpty) {
      throw StateError(error);
    }
    return ProviderInstanceDto.fromJson(payload['instance'] as Map<String, dynamic>);
  }

  @override
  Future<ProviderInstanceDto> updateInstance({
    required String providerInstanceId,
    String? displayName,
    String? defaultModel,
    String? baseUrl,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.instance.update',
      payload: {
        'provider_instance_id': providerInstanceId,
        if (displayName != null) 'display_name': displayName,
        if (defaultModel != null) 'default_model': defaultModel,
        if (baseUrl != null) 'base_url': baseUrl,
        if (protocol != null) 'protocol': protocol,
        if (requestsPerMinute != null) 'requests_per_minute': requestsPerMinute,
        if (allowAutoFailover != null) 'allow_auto_failover': allowAutoFailover,
        if (abilities != null)
          'abilities': [
            for (final entry in abilities.entries)
              {'ability': entry.key, 'enabled': entry.value},
          ],
      },
      expectedEvent: 'provider.instance.updated',
      agent: agent,
    );
    final error = payload['error']?.toString();
    if (error != null && error.isNotEmpty) {
      throw StateError(error);
    }
    return ProviderInstanceDto.fromJson(payload['instance'] as Map<String, dynamic>);
  }

  @override
  Future<ProviderInstanceDto> updateInstanceWithCredential({
    required String providerInstanceId,
    String? baseUrl,
    String? apiKey,
    String? credentialAction,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.instance.update',
      payload: {
        'provider_instance_id': providerInstanceId,
        if (baseUrl != null) 'base_url': baseUrl,
        if (apiKey != null) 'api_key': apiKey,
        if (credentialAction != null) 'credential_action': credentialAction,
      },
      expectedEvent: 'provider.instance.updated',
      agent: agent,
    );
    final error =
        payload['error']?.toString() ?? payload['error_code']?.toString();
    if (error != null && error.isNotEmpty) {
      throw StateError(error);
    }
    return ProviderInstanceDto.fromJson(payload['instance'] as Map<String, dynamic>);
  }

  @override
  Future<ProviderAbilitySetResultDto> setAbility({
    required String providerInstanceId,
    required String ability,
    required bool enabled,
    String? replacementInstanceId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.ability.set',
      payload: {
        'provider_instance_id': providerInstanceId,
        'ability': ability,
        'enabled': enabled,
        if (replacementInstanceId != null)
          'replacement_instance_id': replacementInstanceId,
      },
      expectedEvent: 'provider.ability.result',
      agent: agent,
    );
    return ProviderAbilitySetResultDto.fromJson(payload);
  }

  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.instance.rename',
      payload: {
        'provider_instance_id': providerInstanceId,
        'display_name': displayName,
      },
      expectedEvent: 'provider.instance.renamed',
      agent: agent,
    );
    return ProviderInstanceDto.fromJson(payload['instance'] as Map<String, dynamic>);
  }

  @override
  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    await _request(
      command: 'provider.instance.remove',
      payload: {'provider_instance_id': providerInstanceId},
      expectedEvent: 'provider.instance.removed',
      agent: agent,
    );
  }

  @override
  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) => _setDefault(providerInstanceId: providerInstanceId, agent: agent);

  @override
  Future<void> setChatDefault({
    required String providerInstanceId,
    String? defaultModel,
    DeviceConfig? agent,
  }) async {
    final model = defaultModel?.trim();
    if (model == null || model.isEmpty) {
      await _setDefault(providerInstanceId: providerInstanceId, agent: agent);
      return;
    }
    // Detect support BEFORE any mutating request. An older Agent omits
    // `supports_atomic_chat_default` and its handler would ignore the
    // model field while committing the provider alone, so on absence we
    // write nothing at all and surface the typed refusal.
    final readiness = await setupStatus(agent: agent);
    if (!readiness.supportsAtomicChatDefault) {
      throw const ProviderDefaultError('atomic_chat_default_unsupported');
    }
    await _setDefault(
      providerInstanceId: providerInstanceId,
      defaultModel: model,
      agent: agent,
      requireModelEcho: true,
    );
  }

  Future<void> _setDefault({
    required String providerInstanceId,
    String? defaultModel,
    DeviceConfig? agent,
    bool requireModelEcho = false,
  }) async {
    final payload = await _request(
      command: 'provider.instance.set_default',
      payload: {
        'provider_instance_id': providerInstanceId,
        if (defaultModel != null) 'default_model': defaultModel,
      },
      expectedEvent: 'provider.instance.default_changed',
      agent: agent,
    );
    final error = payload['error']?.toString();
    if (error != null && error.isNotEmpty) {
      throw ProviderDefaultError(
        payload['error_code']?.toString() ?? 'default_changed_refused',
      );
    }
    // A supported Agent echoes the stored model it just committed. Its
    // absence after the probe means the write cannot be confirmed as the
    // atomic pair; surface that instead of treating the reply as success
    // or falling back to further writes.
    final echoed = payload['default_model']?.toString();
    if (requireModelEcho && (echoed == null || echoed.isEmpty)) {
      throw const ProviderDefaultError('default_changed_unconfirmed');
    }
  }

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async {
    final payload = await _request(
      command: 'provider.instance.test',
      payload: {
        'provider_instance_id': providerInstanceId,
        'probe': probe,
      },
      expectedEvent: 'provider.instance.test_result',
      agent: agent,
      // A local engine may need to cold-load its model, so the daemon's probe
      // budget is 90 s; the request must outlive it.
      timeout: const Duration(seconds: 120),
    );
    return payload;
  }

  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.credential.update',
      payload: {
        'provider_instance_id': providerInstanceId,
        'action': action,
        if (apiKey != null) 'api_key': apiKey,
      },
      expectedEvent: 'provider.credential.updated',
      agent: agent,
    );
    final error = payload['error']?.toString();
    if (error != null && error.isNotEmpty) {
      throw StateError(error);
    }
    return CredentialSummaryDto.fromJson(payload['credential'] as Map<String, dynamic>);
  }

  @override
  Future<AuthSessionDto> authReconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.auth.reconnect',
      payload: {'provider_instance_id': providerInstanceId},
      expectedEvent: 'provider_auth_started',
      agent: agent,
    );
    return AuthSessionDto.fromJson(payload);
  }

  @override
  Future<void> authDisconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    await _request(
      command: 'provider.auth.disconnect',
      payload: {'provider_instance_id': providerInstanceId},
      expectedEvent: 'provider.instance.updated',
      agent: agent,
    );
  }

  // ── Plan 29 Model Cache & Recent Commands ──────────────────────────────

  /// In-flight `model.snapshot` keyed by the resolved wire target and transport
  /// generation. The snapshot is a read-only projection, so concurrent callers
  /// for the same target epoch share one request; callers resolving a different
  /// protocol device id or a retired transport never join it.
  final Map<String, _ModelSnapshotFlight> _snapshotsInFlight = {};
  final StreamController<ModelSnapshotPublication> _snapshotPublications =
      StreamController<ModelSnapshotPublication>.broadcast();
  int _snapshotApiCallSequence = 0;
  int _snapshotFlightSequence = 0;

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => _snapshotPublications.stream;

  @override
  int get modelSnapshotStartSequence => _snapshotApiCallSequence;

  @override
  int get modelSnapshotProvenanceSequence => _snapshotFlightSequence;

  String _modelSnapshotFlightKey(ResolvedAgentEndpoint endpoint, int generation) =>
      '${endpoint.scope.name}\u0000${endpoint.protocolDeviceId}\u0000$generation';

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async {
    final target = _targetDevice(agent);
    final endpoint = await _connectionCoordinator.ensureConnectedEndpointForAgent(target);
    return _modelSnapshotFlightKey(
      endpoint,
      _connectionCoordinator.transportGenerationFor(endpoint),
    );
  }

  @override
  String? modelSnapshotCurrentBindingKey({DeviceConfig? agent}) {
    final target = _targetDevice(agent);
    final endpoint = _connectionCoordinator.resolve(target);
    return _modelSnapshotFlightKey(
      endpoint,
      _connectionCoordinator.transportGenerationFor(endpoint),
    );
  }

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return (await readModelSnapshot(agent: agent)).snapshot;
  }

  @override
  Future<ModelSnapshotReadResult> readModelSnapshot({DeviceConfig? agent}) async {
    _snapshotApiCallSequence += 1;
    final currentDeviceId = _connectionCoordinator.currentDeviceId;
    final publicationDeviceId = agent?.canonicalDeviceKey ?? currentDeviceId;
    final isCurrentDevice =
        agent == null || (currentDeviceId.isNotEmpty && agent.ownsProviderDeviceId(currentDeviceId));
    final target = _targetDevice(agent);
    final endpoint = await _connectionCoordinator.ensureConnectedEndpointForAgent(target);
    final transportGeneration = _connectionCoordinator.transportGenerationFor(endpoint);
    final flightKey = _modelSnapshotFlightKey(endpoint, transportGeneration);
    final existing = _snapshotsInFlight[flightKey];
    if (existing != null) {
      existing.addTarget(publicationDeviceId, target, isCurrentDevice);
      final snapshot = await _awaitFlightForTarget(existing, target);
      return ModelSnapshotReadResult(
        snapshot: snapshot,
        transportKey: flightKey,
        startSequence: existing.startSequence,
      );
    }

    final flight = _ModelSnapshotFlight(
      endpoint,
      transportGeneration,
      ++_snapshotFlightSequence,
    );
    flight.addTarget(publicationDeviceId, target, isCurrentDevice);
    final future =
        _request(
          command: 'model.snapshot',
          payload: const {},
          expectedEvent: 'model.snapshot_result',
          agent: agent,
          endpoint: endpoint,
        ).then((payload) {
          final snapshot = ModelCacheSnapshotDto.fromJson(payload);
          if (!_snapshotPublications.isClosed) {
            final currentIds = <String>{};
            final currentDeviceIds = <String>{};
            for (final target in flight.targets) {
              if (!_isCurrentBinding(flight, target.device)) continue;
              currentIds.add(target.deviceId);
              if (target.isCurrentDevice) currentDeviceIds.add(target.deviceId);
            }
            for (final deviceId in currentIds) {
              _snapshotPublications.add(
                ModelSnapshotPublication(
                  deviceId: deviceId.isEmpty ? null : deviceId,
                  snapshot: snapshot,
                  isCurrentDevice: currentDeviceIds.contains(deviceId),
                  transportKey: flightKey,
                  startSequence: flight.startSequence,
                ),
              );
            }
          }
          return snapshot;
        });
    flight.future = future;
    _snapshotsInFlight[flightKey] = flight;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_snapshotsInFlight[flightKey], flight)) {
          _snapshotsInFlight.remove(flightKey);
        }
      }),
    );
    final snapshot = await _awaitFlightForTarget(flight, target);
    return ModelSnapshotReadResult(
      snapshot: snapshot,
      transportKey: flightKey,
      startSequence: flight.startSequence,
    );
  }

  bool _isCurrentBinding(_ModelSnapshotFlight flight, DeviceConfig target) {
    final current = _connectionCoordinator.resolve(target);
    return current.scope == flight.endpoint.scope &&
        current.protocolDeviceId == flight.endpoint.protocolDeviceId &&
        _connectionCoordinator.transportGenerationFor(current) == flight.transportGeneration;
  }

  Future<ModelCacheSnapshotDto> _awaitFlightForTarget(
    _ModelSnapshotFlight flight,
    DeviceConfig target,
  ) {
    return flight.future.then((snapshot) {
      if (!_isCurrentBinding(flight, target)) {
        throw StateError('Model snapshot transport binding changed before completion.');
      }
      return snapshot;
    });
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {
    // model.refresh emits a non-final `started` event first, then `updated`
    // (success) or `failed` (error). Complete only on the terminal statuses;
    // completing on `started` would read the snapshot before the refresh
    // finishes (Plan 29 §11.3).
    final result = await _request(
      command: 'model.refresh',
      payload: {
        'provider_instance_id': providerInstanceId,
        'manual': manual,
      },
      expectedEvent: 'model.cache_updated',
      agent: agent,
      timeout: const Duration(seconds: 20),
      payloadFilter: (p) {
        final status = p['status']?.toString();
        return status == 'updated' || status == 'failed';
      },
    );
    final status = result['status']?.toString();
    if (status == 'failed') {
      throw StateError(
        'Model refresh failed: ${result['error'] ?? 'unknown error'}',
      );
    }
  }

  StreamController<ModelCacheUpdateEvent>? _modelUpdatesController;
  StreamSubscription<Map<String, dynamic>>? _localUpdatesSub;
  StreamSubscription<Map<String, dynamic>>? _cloudUpdatesSub;

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates {
    _modelUpdatesController ??= StreamController<ModelCacheUpdateEvent>.broadcast(
      onListen: _startModelUpdates,
      onCancel: _stopModelUpdates,
      sync: true,
    );
    return _modelUpdatesController!.stream;
  }

  void _startModelUpdates() {
    _localUpdatesSub = _connectionCoordinator.localSocketService.events.listen(
      (e) => _handleModelUpdateEvent(e, isLocalTransport: true),
      onError: (Object _, StackTrace __) {
        // Absorb source transport errors safely without forwarding raw payload,
        // credentials, or diagnostic leaks to listeners, retaining prior authority.
      },
    );
    _cloudUpdatesSub = _connectionCoordinator.cloudSocketService.events.listen(
      (e) => _handleModelUpdateEvent(e, isLocalTransport: false),
      onError: (Object _, StackTrace __) {
        // Absorb source transport errors safely without forwarding raw payload,
        // credentials, or diagnostic leaks to listeners, retaining prior authority.
      },
    );
  }

  void _stopModelUpdates() {
    final localSub = _localUpdatesSub;
    _localUpdatesSub = null;
    if (localSub != null) {
      unawaited(localSub.cancel());
    }
    final cloudSub = _cloudUpdatesSub;
    _cloudUpdatesSub = null;
    if (cloudSub != null) {
      unawaited(cloudSub.cancel());
    }
  }

  void _handleModelUpdateEvent(
    Map<String, dynamic> rawEvent, {
    required bool isLocalTransport,
  }) {
    final eventType =
        rawEvent['event']?.toString() ?? rawEvent['message_type']?.toString() ?? rawEvent['type']?.toString();
    if (eventType != 'model.cache_updated') return;

    final rawDev = rawEvent['device_id'];
    final rawHw = rawEvent['hardware_id'];

    if (rawDev != null && (rawDev is! String || rawDev.trim().isEmpty)) {
      return;
    }
    if (rawHw != null && (rawHw is! String || rawHw.trim().isEmpty)) {
      return;
    }

    final dev = rawDev is String ? rawDev.trim() : null;
    final hw = rawHw is String ? rawHw.trim() : null;

    final String? deviceId;
    if (isLocalTransport) {
      if (hw != null && hw.isNotEmpty) {
        deviceId = hw;
      } else if (dev != null && dev.isNotEmpty) {
        deviceId = dev;
      } else {
        final current = _connectionCoordinator.currentDeviceId.trim();
        deviceId = current.isNotEmpty ? current : null;
      }
    } else {
      if (dev != null && dev.isNotEmpty) {
        deviceId = dev;
      } else if (hw != null && hw.isNotEmpty) {
        deviceId = hw;
      } else {
        deviceId = null;
      }
    }

    if (deviceId == null || deviceId.isEmpty) return;

    final update = ModelCacheUpdateEvent.tryParse(rawEvent, deviceId: deviceId);
    if (update != null && update.providerInstanceId.isNotEmpty && update.deviceId != null) {
      if (_modelUpdatesController?.hasListener == true) {
        _modelUpdatesController?.add(update);
      }
    }
  }

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async {
    final payload = await _request(
      command: 'model.recent.list',
      payload: const {},
      expectedEvent: 'model.recent.recent_result',
      agent: agent,
    );
    final list =
        (payload['recent'] as List?)?.map((e) => RecentModelDto.fromJson(e as Map<String, dynamic>)).toList() ??
        const <RecentModelDto>[];
    return list;
  }

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {
    await _request(
      command: 'model.recent.record',
      payload: {
        'provider_instance_id': providerInstanceId,
        'model_id': modelId,
      },
      expectedEvent: 'model.recent.recent_recorded',
      agent: agent,
    );
  }

  // ── Task 55: Provider account usage limits ─────────────────────────────

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.usage.get',
      payload: {'provider_instance_id': providerInstanceId},
      expectedEvent: 'provider.usage.result',
      agent: agent,
      timeout: const Duration(seconds: 20),
    );
    return ProviderUsageResultDto.fromJson(payload);
  }

  @override
  Future<ProviderUsageResetResultDto> usageReset({
    required String providerInstanceId,
    required String idempotencyKey,
    String? confirmationToken,
    String? creditId,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.usage.reset',
      payload: {
        'provider_instance_id': providerInstanceId,
        'idempotency_key': idempotencyKey,
        if (confirmationToken != null) 'confirmation_token': confirmationToken,
        // Targets the credit whose row was pressed; absent keeps the legacy
        // request so an older daemon still spends its default credit.
        if (creditId != null) 'credit_id': creditId,
      },
      expectedEvent: 'provider.usage.reset_result',
      agent: agent,
      timeout: const Duration(seconds: 40),
    );
    return ProviderUsageResetResultDto.fromJson(payload);
  }

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async {
    final payload = await _request(
      command: 'provider.usage.support',
      payload: {'provider_instance_ids': providerInstanceIds},
      expectedEvent: 'provider.usage.support_result',
      agent: agent,
    );
    return ProviderUsageSupportDto.fromJson(payload);
  }

  DeviceConfig _targetDevice(DeviceConfig? agent) =>
      agent ??
      DeviceConfig(
        id: _connectionCoordinator.currentDeviceId,
        name: DeviceConfig.localPlaceholderName,
        hardwareId: _connectionCoordinator.currentDeviceId,
        isOnline: _connectionCoordinator.localSocketService.isConnected,
      );

  Future<Map<String, dynamic>> _request({
    required String command,
    required Map<String, dynamic> payload,
    required String expectedEvent,
    required DeviceConfig? agent,
    Duration timeout = const Duration(seconds: 10),
    ResolvedAgentEndpoint? endpoint,

    /// Optional predicate over the payload; the response is matched only when
    /// it returns true. Used to disambiguate multi-stage responses (e.g.
    /// model.refresh emits `started`, `updated`, and `failed` under the same
    /// event name + request_id — only `updated`/`failed` complete the request).
    bool Function(Map<String, dynamic> payload)? payloadFilter,
  }) async {
    final target = _targetDevice(agent);
    if (endpoint != null) {
      return _commandClient.requestViaEndpoint(
        endpoint: endpoint,
        device: target,
        command: command,
        payload: payload,
        expectedEvent: expectedEvent,
        timeout: timeout,
        payloadMatches: payloadFilter,
      );
    }
    return _commandClient.request(
      device: target,
      command: command,
      payload: payload,
      expectedEvent: expectedEvent,
      timeout: timeout,
      payloadMatches: payloadFilter,
    );
  }
}

class _ModelSnapshotFlight {
  _ModelSnapshotFlight(this.endpoint, this.transportGeneration, this.startSequence);

  final ResolvedAgentEndpoint endpoint;
  final int transportGeneration;
  final int startSequence;
  late Future<ModelCacheSnapshotDto> future;
  final List<_ModelSnapshotTarget> targets = [];

  void addTarget(String deviceId, DeviceConfig device, bool isCurrentDevice) {
    targets.add(_ModelSnapshotTarget(deviceId, device, isCurrentDevice));
  }
}

class _ModelSnapshotTarget {
  const _ModelSnapshotTarget(this.deviceId, this.device, this.isCurrentDevice);

  final String deviceId;
  final DeviceConfig device;
  final bool isCurrentDevice;
}
