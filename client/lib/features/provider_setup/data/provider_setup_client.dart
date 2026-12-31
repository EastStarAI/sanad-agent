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

/// Abstract data-layer contract for the provider/model socket commands.
/// Extended in Plan 29 for multi-instance support and persistent model caching.
abstract class ProviderSetupClient {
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
