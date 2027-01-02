import 'dart:async';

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

/// One complete model-picker catalog answer for a device: the model cache
/// snapshot and the recently used models read alongside it.
class ModelPickerCatalogAnswer {
  const ModelPickerCatalogAnswer({required this.snapshot, required this.recent});

  final ModelCacheSnapshotDto snapshot;
  final List<RecentModelDto> recent;
}

/// Thrown when a picker read belongs to a device whose answers were dropped
/// (removed from inventory or signed out) before the read completed.
class ModelPickerCatalogRetired implements Exception {
  const ModelPickerCatalogRetired();
}

/// The last Add provider picker answer read for one device in this run of the
/// app: templates, connections, and readiness. Held in memory only, carries no
/// secret, and is dropped with the device's picker answers.
class AddProviderSnapshot {
  const AddProviderSnapshot({
    required this.templates,
    required this.instances,
    required this.readiness,
  });

  final List<ProviderTemplateDto> templates;
  final List<ProviderInstanceDto> instances;
  final ProviderReadinessDto readiness;
}

/// One in-flight picker catalog read and the transport binding it started
/// on. The map slot doubles as the read's publish token: a read that a
/// newer-binding successor replaced is no longer the slot holder and must
/// never publish its answer over the successor's.
class _PickerCatalogFlight {
  _PickerCatalogFlight(this.binding);

  final String? binding;
  Future<ModelPickerCatalogAnswer>? future;
}

/// Abstract data-layer contract for the provider/model socket commands.
/// Extended in Plan 29 for multi-instance support and persistent model caching.
abstract class ProviderSetupClient {
  /// The last picker catalog answer read for each device in this run of the
  /// app. A picker window opens on it at once and reads again quietly behind
  /// the updating line; [DeviceCubit] drops answers of devices that leave the
  /// inventory or on sign-out, and retires late reads.
  final Map<String, ModelPickerCatalogAnswer> _pickerAnswers = {};
  final Map<String, AddProviderSnapshot> _addProviderSnapshots = {};
  final Map<String, _PickerCatalogFlight> _pickerReads = {};
  final Map<String, int> _pickerGenerations = {};
  Set<String>? _livePickerDevices;
  int _pickerSession = 0;

  static String _pickerDeviceKey(DeviceConfig? agent) => agent?.canonicalDeviceKey ?? 'local';

  bool _pickerLive(String key, int session, int generation) =>
      session == _pickerSession &&
      (_livePickerDevices?.contains(key) ?? true) &&
      generation == (_pickerGenerations[key] ?? 0);

  /// The device's present transport binding, as the snapshot client already
  /// tells its generations apart; null when this client does not model
  /// binding provenance (legacy fakes). Never throws: a client that cannot
  /// answer simply qualifies no read by binding.
  String? _presentPickerBinding(DeviceConfig? agent) {
    try {
      return modelSnapshotCurrentBindingKey(agent: agent);
    } catch (_) {
      return null;
    }
  }

  /// The last catalog answer read for [agent]'s device, null until read.
  ModelPickerCatalogAnswer? cachedPickerCatalog({DeviceConfig? agent}) {
    final key = _pickerDeviceKey(agent);
    if (!(_livePickerDevices?.contains(key) ?? true)) return null;
    return _pickerAnswers[key];
  }

  /// The last Add provider picker snapshot read for [agent]'s device, null
  /// until that device has been read this run.
  AddProviderSnapshot? cachedAddProviderSnapshot({DeviceConfig? agent}) {
    final key = _pickerDeviceKey(agent);
    if (!(_livePickerDevices?.contains(key) ?? true)) return null;
    return _addProviderSnapshots[key];
  }

  /// Captures the picker session and device generation at the start of an Add
  /// provider read. Pass both to [rememberAddProviderSnapshot] so a read
  /// retired by sign-out or by removal and re-add of the device is never
  /// remembered.
  ({int session, int generation}) captureAddProviderRead({
    DeviceConfig? agent,
  }) {
    final key = _pickerDeviceKey(agent);
    final generation = _pickerGenerations.putIfAbsent(key, () => 0);
    return (session: _pickerSession, generation: generation);
  }

  /// Checks the original device and account when a picker hands off to Add provider.
  bool Function() capturePickerOwnership({DeviceConfig? agent}) {
    final binding = captureAddProviderRead(agent: agent);
    return () => _pickerLive(_pickerDeviceKey(agent), binding.session, binding.generation);
  }

  /// Remembers one Add provider picker snapshot for [agent]'s device. A device
  /// already dropped by the inventory boundary never gets a late write, and a
  /// read from a previous session or device generation is ignored.
  void rememberAddProviderSnapshot(
    AddProviderSnapshot snapshot, {
    DeviceConfig? agent,
    required int session,
    required int generation,
  }) {
    final key = _pickerDeviceKey(agent);
    if (!_pickerLive(key, session, generation)) return;
    _addProviderSnapshots[key] = snapshot;
  }

  /// Drops the kept picker answers of devices not in [liveDeviceIds].
  ///
  /// [reset] clears every answer (even one of a retained local inventory) and
  /// retires in-flight reads across sign-out.
  void retainPickerDevices(Set<String> liveDeviceIds, {bool reset = false}) {
    if (reset) _pickerSession++;
    _livePickerDevices = liveDeviceIds;
    final keys = <String>{
      ..._pickerAnswers.keys,
      ..._addProviderSnapshots.keys,
      ..._pickerReads.keys,
      ..._pickerGenerations.keys,
    };
    for (final key in keys) {
      if (reset || !liveDeviceIds.contains(key)) {
        _pickerGenerations[key] = (_pickerGenerations[key] ?? 0) + 1;
        _pickerAnswers.remove(key);
        _addProviderSnapshots.remove(key);
        _pickerReads.remove(key)?.future?.ignore();
      }
    }
  }

  /// Reads the picker catalog for [agent]'s device once: a request already
  /// running for the same device on the same transport binding is joined
  /// instead of starting another; on a newer binding (a reconnect or an
  /// endpoint change) a new read starts and the overtaken read never
  /// publishes over its successor nor delivers its failure to it. The saved
  /// answer stays keyed by device alone.
  ///
  /// A device with a remembered answer refreshes its known providers and then
  /// reads one fresh snapshot and recent list; a first read takes the snapshot
  /// first, surfaces it through [onBaseAnswer], refreshes providers, and reads
  /// the fresh answer. A retired device read throws [ModelPickerCatalogRetired]
  /// and never writes the cache.
  Future<ModelPickerCatalogAnswer> readPickerCatalog({
    DeviceConfig? agent,
    bool manual = false,
    void Function(ModelPickerCatalogAnswer answer)? onBaseAnswer,
  }) {
    final key = _pickerDeviceKey(agent);
    final binding = _presentPickerBinding(agent);
    final running = _pickerReads[key];
    final runningFuture = running?.future;
    if (running != null && runningFuture != null && running.binding == binding) {
      return runningFuture;
    }
    final session = _pickerSession;
    final generation = _pickerGenerations[key] ?? 0;
    final flight = _PickerCatalogFlight(binding);
    _pickerReads[key] = flight;
    final future = _runPickerCatalogRead(
      agent: agent,
      key: key,
      flight: flight,
      manual: manual,
      session: session,
      generation: generation,
      onBaseAnswer: onBaseAnswer,
    );
    flight.future = future;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_pickerReads[key], flight)) _pickerReads.remove(key)?.future?.ignore();
      }),
    );
    return future;
  }

  Future<ModelPickerCatalogAnswer> _runPickerCatalogRead({
    required DeviceConfig? agent,
    required String key,
    required _PickerCatalogFlight flight,
    required bool manual,
    required int session,
    required int generation,
    required void Function(ModelPickerCatalogAnswer answer)? onBaseAnswer,
  }) async {
    void ensureLive() {
      // A read a newer-binding successor replaced in the slot is retired:
      // it publishes nothing (no cache write, no base answer) and its
      // failure reaches only its own caller.
      if (!_pickerLive(key, session, generation) || !identical(_pickerReads[key], flight)) {
        throw const ModelPickerCatalogRetired();
      }
    }

    Future<List<RecentModelDto>?> recentOrNull() async {
      try {
        return await modelRecentList(agent: agent);
      } catch (_) {
        return null;
      }
    }

    ensureLive();
    final remembered = _pickerAnswers[key];
    if (remembered != null) {
      // Quiet reopen: the remembered list is on screen. Refresh its providers
      // and read one fresh snapshot + recent list (no snapshot before).
      for (final instance in remembered.snapshot.instances) {
        try {
          await modelRefresh(providerInstanceId: instance.id, manual: manual, agent: agent);
        } catch (_) {}
        ensureLive();
      }
      final snapshotFuture = modelSnapshot(agent: agent);
      final recentFuture = recentOrNull();
      ModelCacheSnapshotDto? fresh;
      try {
        fresh = await snapshotFuture;
      } catch (_) {
        fresh = null;
      }
      final recent = await recentFuture;
      ensureLive();
      if (fresh == null) return remembered;
      final answer = ModelPickerCatalogAnswer(
        snapshot: fresh,
        recent: recent ?? remembered.recent,
      );
      _pickerAnswers[key] = answer;
      return answer;
    }

    // First read: the snapshot carries the list at once, then providers refresh
    // and one fresh snapshot + recent list becomes the answer.
    final baseSnapshotFuture = modelSnapshot(agent: agent);
    final baseRecentFuture = recentOrNull();
    ModelCacheSnapshotDto? base;
    try {
      base = await baseSnapshotFuture;
    } catch (_) {
      base = null;
    }
    final baseRecent = await baseRecentFuture;
    ensureLive();
    if (base == null) {
      return _fallbackPickerRead(agent: agent, key: key, manual: manual, ensureLive: ensureLive);
    }
    final baseAnswer = ModelPickerCatalogAnswer(
      snapshot: base,
      recent: baseRecent ?? const [],
    );
    _pickerAnswers[key] = baseAnswer;
    onBaseAnswer?.call(baseAnswer);
    ensureLive();
    for (final instance in base.instances) {
      try {
        await modelRefresh(providerInstanceId: instance.id, manual: manual, agent: agent);
      } catch (_) {}
      ensureLive();
    }
    if (base.instances.isEmpty) {
      final recent = await recentOrNull();
      ensureLive();
      final answer = ModelPickerCatalogAnswer(
        snapshot: base,
        recent: recent ?? baseAnswer.recent,
      );
      _pickerAnswers[key] = answer;
      return answer;
    }
    return _freshPickerAnswer(
      agent: agent,
      key: key,
      fallback: baseAnswer,
      ensureLive: ensureLive,
    );
  }

  Future<ModelPickerCatalogAnswer> _fallbackPickerRead({
    required DeviceConfig? agent,
    required String key,
    required bool manual,
    required void Function() ensureLive,
  }) async {
    ensureLive();
    final snapshotFuture = modelSnapshot(agent: agent);
    List<RecentModelDto>? recent;
    Future<List<RecentModelDto>?> recentOrNull() async {
      try {
        return await modelRecentList(agent: agent);
      } catch (_) {
        return null;
      }
    }
    final recentFuture = recentOrNull();
    ModelCacheSnapshotDto? snapshot;
    Object? snapshotError;
    try {
      snapshot = await snapshotFuture;
    } catch (error) {
      snapshotError = error;
    }
    recent = await recentFuture;
    ensureLive();
    if (snapshot == null) {
      throw snapshotError ?? StateError('model snapshot unavailable');
    }
    for (final instance in snapshot.instances) {
      try {
        await modelRefresh(providerInstanceId: instance.id, manual: manual, agent: agent);
      } catch (_) {}
      ensureLive();
    }
    if (snapshot.instances.isEmpty) {
      final nextRecent = await recentOrNull();
      ensureLive();
      final answer = ModelPickerCatalogAnswer(
        snapshot: snapshot,
        recent: nextRecent ?? recent ?? const [],
      );
      _pickerAnswers[key] = answer;
      return answer;
    }
    final fallbackAnswer = ModelPickerCatalogAnswer(
      snapshot: snapshot,
      recent: recent ?? const [],
    );
    return _freshPickerAnswer(
      agent: agent,
      key: key,
      fallback: fallbackAnswer,
      ensureLive: ensureLive,
      requireFresh: true,
    );
  }

  Future<ModelPickerCatalogAnswer> _freshPickerAnswer({
    required DeviceConfig? agent,
    required String key,
    required ModelPickerCatalogAnswer fallback,
    required void Function() ensureLive,
    bool requireFresh = false,
  }) async {
    final freshFuture = modelSnapshot(agent: agent);
    final recentFuture = () async {
      try {
        return await modelRecentList(agent: agent);
      } catch (_) {
        return null;
      }
    }();
    ModelCacheSnapshotDto? fresh;
    Object? freshError;
    try {
      fresh = await freshFuture;
    } catch (error) {
      freshError = error;
    }
    final recent = await recentFuture;
    ensureLive();
    if (fresh == null) {
      if (requireFresh) {
        throw freshError ?? StateError('model snapshot unavailable');
      }
      return fallback;
    }
    final answer = ModelPickerCatalogAnswer(
      snapshot: fresh,
      recent: recent ?? fallback.recent,
    );
    _pickerAnswers[key] = answer;
    return answer;
  }

  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent});

  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent});

  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  });

  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  });

  Future<AuthPollDto> authSubmit({
    required String sessionId,
    required String code,
    DeviceConfig? agent,
  });

  Future<void> authCancel({
    required String sessionId,
    DeviceConfig? agent,
  });

  Future<String> authStatus({
    required String providerId,
    String? providerInstanceId,
    DeviceConfig? agent,
  });

  Future<List<ModelOptionsDto>> modelOptions({
    String? providerId,
    bool fetchLive = false,
    DeviceConfig? agent,
  });

  // ── Plan 29 Multi-Instance Commands ────────────────────────────────────

  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent});

  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent});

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
  });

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
  });

  /// Updates the server address together with its key answer in one
  /// `provider.instance.update`: [apiKey] replaces the stored key in the same
  /// command, [credentialAction] `remove` drops it with the address change.
  Future<ProviderInstanceDto> updateInstanceWithCredential({
    required String providerInstanceId,
    String? baseUrl,
    String? apiKey,
    String? credentialAction,
    DeviceConfig? agent,
  }) {
    throw UnimplementedError('updateInstanceWithCredential');
  }

  /// Sets one ability's enabled state (`provider.ability.set`).
  ///
  /// [replacementInstanceId] carries the chat replacement when turning chat off
  /// on the present default; leaving it null leaves chat unassigned.
  Future<ProviderAbilitySetResultDto> setAbility({
    required String providerInstanceId,
    required String ability,
    required bool enabled,
    String? replacementInstanceId,
    DeviceConfig? agent,
  }) {
    throw UnimplementedError('setAbility');
  }

  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  });

  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  });

  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  });

  /// Sets the chat default provider and model together, or neither.
  ///
  /// The pair only ever lands through the single atomic
  /// `provider.instance.set_default` write carrying `default_model`.
  /// [ProviderSetupClientImpl] probes readiness for
  /// `supports_atomic_chat_default` BEFORE sending that write; on an Agent
  /// without the advertisement it refuses without writing anything, because
  /// the older handler would commit the provider alone and silently keep
  /// the provider's previous model. The base implementation has no atomic
  /// path at all, so it refuses the same way and writes nothing. A missing
  /// model keeps the provider-only meaning of [setInstanceDefault].
  Future<void> setChatDefault({
    required String providerInstanceId,
    String? defaultModel,
    DeviceConfig? agent,
  }) async {
    final model = defaultModel?.trim();
    if (model == null || model.isEmpty) {
      await setInstanceDefault(
        providerInstanceId: providerInstanceId,
        agent: agent,
      );
      return;
    }
    throw const ProviderDefaultError('atomic_chat_default_unsupported');
  }

  /// Verifies a provider instance's connection.
  ///
  /// [probe] runs the optional generation check against the instance's selected
  /// model. Setup gates pass `false`: discovery alone decides whether the
  /// credential or endpoint is wrong, so a rejected probe can never block a
  /// valid setup (issue 339 review).
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  });

  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  });

  Future<AuthSessionDto> authReconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  });

  Future<void> authDisconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  });

  // ── Plan 29 Model Cache & Recent Commands ──────────────────────────────

  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent});

  /// Transport-provenance-bearing read used by ordering owners. The concrete
  /// default wraps [modelSnapshot] for fakes that only allocate a monotonic API
  /// call sequence; [ProviderSetupClientImpl] overrides it so a joined future
  /// carries the exact wire-flight binding key and wire start sequence shared
  /// with its stream publication.
  Future<ModelSnapshotReadResult> readModelSnapshot({DeviceConfig? agent}) async {
    final before = modelSnapshotStartSequence;
    final snapshot = await modelSnapshot(agent: agent);
    final after = modelSnapshotStartSequence;
    return ModelSnapshotReadResult(
      snapshot: snapshot,
      startSequence: after != before ? after : null,
    );
  }

  /// Opaque resolved transport binding identity for `model.snapshot` requests
  /// on [agent] (scope + protocol device id + transport generation in the
  /// production transport). Fakes may leave the default when they do not model
  /// transport rebinding.
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async => '';

  /// Side-effect-free current transport binding identity for `model.snapshot`
  /// requests on [agent], resolved from existing endpoint selection without
  /// connecting or touching delivery presence. Used only to qualify cached
  /// authority on fresh hits; a `null` means the concrete client does not
  /// model transport binding provenance (legacy fakes).
  String? modelSnapshotCurrentBindingKey({DeviceConfig? agent}) => null;

  /// Monotonic API-call sequence used only by the wrappers for fakes that do
  /// not expose wire-flight provenance. It is not the wire-flight origin when
  /// a caller joins an already outstanding request.
  int get modelSnapshotStartSequence => 0;

  /// Latest allocated transport wire-flight start sequence, used to record
  /// invalidation/capability cutoffs comparable with
  /// [ModelSnapshotReadResult.startSequence] and
  /// [ModelSnapshotPublication.startSequence].
  int get modelSnapshotProvenanceSequence => modelSnapshotStartSequence;

  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  });

  /// Broadcast stream of model cache update events (`started`, `updated`, `failed`)
  /// emitted on terminal model refreshes and authoritative daemon notifications.
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream.empty();

  /// Broadcast stream of successful `model.snapshot` results, so a consumer
  /// whose own load failed can adopt a later snapshot another consumer loaded
  /// for the same device instead of staying on its failure surface.
  Stream<ModelSnapshotPublication> get modelSnapshots => const Stream.empty();

  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent});

  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  });

  // ── Task 55: Provider account usage limits ─────────────────────────────

  /// Fetches a usage snapshot for [providerInstanceId]. Returns a typed result
  /// (available / unsupported / unavailable / auth_required / failed).
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => ProviderUsageResultDto(
    status: 'unsupported',
    providerInstanceId: providerInstanceId,
  );

  Future<ProviderUsageResetResultDto> usageReset({
    required String providerInstanceId,
    required String idempotencyKey,
    String? confirmationToken,
    String? creditId,
    DeviceConfig? agent,
  }) async => ProviderUsageResetResultDto(
    status: 'unsupported',
    providerInstanceId: providerInstanceId,
    // The Client renders this status in the interface locale; a daemon-facing
    // English sentence here would bypass localization (Plan 463).
    message: '',
  );

  /// Returns a per-instance support map so the client can decide which
  /// instances warrant a `Usage & limits` disclosure without a full fetch.
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => ProviderUsageSupportDto(
    support: {for (final id in providerInstanceIds) id: false},
  );
}

/// A provider default write the Agent refused with a typed code.
class ProviderDefaultError implements Exception {
  const ProviderDefaultError(this.code);

  final String code;

  @override
  String toString() => 'ProviderDefaultError($code)';
}

/// One accepted `model.snapshot` read together with its transport provenance.
///
/// [transportKey] is the resolved wire binding that produced the DTO and
/// [startSequence] is the wire-flight start allocated when that flight was
/// dispatched, not the API-call sequence of a caller that joined it.
class ModelSnapshotReadResult {
  const ModelSnapshotReadResult({
    required this.snapshot,
    this.transportKey,
    this.startSequence,
  });

  final ModelCacheSnapshotDto snapshot;
  final String? transportKey;
  final int? startSequence;
}

/// One successful `model.snapshot` result for the resolved target device.
///
/// [deviceId] is the id the request was resolved and coalesced under: the
/// explicit device, or this machine's device id when the caller passed none.
/// It is `null` only when no device id could be resolved at all.
/// [isCurrentDevice] marks a request that targeted this machine.
class ModelSnapshotPublication {
  const ModelSnapshotPublication({
    required this.deviceId,
    required this.snapshot,
    this.isCurrentDevice = false,
    this.transportKey,
    this.startSequence,
  });

  final String? deviceId;
  final ModelCacheSnapshotDto snapshot;
  final bool isCurrentDevice;

  /// Resolved transport binding key that produced this publication, when
  /// known. Owners reject publications from a retired binding/generation.
  final String? transportKey;

  /// Transport flight start sequence, used to reject publications from a
  /// request started before an authoritative invalidation/capability update.
  final int? startSequence;
}
