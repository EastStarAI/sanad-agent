import 'dart:async';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/cli/models/runtime_retry_state.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/provider_history_projection_exception.dart';
import 'package:sanad_agent/engine/adapters/provider_payload_decode_exception.dart';
import 'package:sanad_agent/engine/runtime/runner_recovery_coordinator.dart';
import 'package:sanad_agent/engine/runtime/turn_route_state.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

/// The same envelope with no reset field at all: only the generic header.
const String _usageWindowPayloadNoReset =
    '{"error":{"type":"usage_limit_reached","message":"The usage limit has '
    'been reached"}}';

/// Only the members the projection-rejection branch may read are implemented;
/// any failover, retry, route or profile hook throws from [Fake], so reaching
/// one fails the test.
class _TurnRoute extends Fake implements TurnRouteState {
  @override
  String? get turnRequestId => 'turn-1';
}

class _Host extends Fake implements RunnerRecoveryHost {
  @override
  final TurnRouteState turnRoute = _TurnRoute();

  @override
  String get sessionId => 'session-1';

  @override
  String? get authoritativeRunId => 'run-1';

  @override
  String? get authoritativeWorkItemId => 'work-1';

  @override
  int? get authoritativeGeneration => 1;
}

class _FailoverRoute extends Fake implements TurnRouteState {
  @override
  String? get turnRequestId => 'turn-1';

  String? rewrittenProvider;

  @override
  void rewriteQueuedProvider(String newProviderId) {
    rewrittenProvider = newProviderId;
  }
}

class _FailoverHost extends _Host {
  final _FailoverRoute _route = _FailoverRoute();

  @override
  _FailoverRoute get turnRoute => _route;

  String? updatedProvider;
  String? resolvedProvider;

  @override
  void updateSessionProviderId(String candidateId) {
    updatedProvider = candidateId;
  }

  @override
  void resolveTurnCapabilityProfile({
    required String providerInstanceId,
    required String modelId,
  }) {
    resolvedProvider = providerInstanceId;
  }
}

/// A host that behaves like the runner on the automatic-retry path: the retry
/// wake keeps durable ownership, and nothing else is touched by the decision
/// under test.
class _RetryHost extends _Host {
  @override
  bool claimOwnedAutomaticRetry() => true;
}

/// A host whose session is a real persisted session, so the chain test can read
/// the durable projection for the turn it just failed.
class _ChainHost extends _RetryHost {
  @override
  final String sessionId;

  _ChainHost(this.sessionId);
}

/// A turn route whose wake path is observable without touching a real session.
class _WakeTurnRoute extends _TurnRoute {
  @override
  void refreshFromSession() {}

  @override
  ({String? providerId, String? model, String? baseUrl, String? apiKey})
  resolveTurnRouting() {
    return (providerId: null, model: null, baseUrl: null, apiKey: null);
  }
}

/// A host that records how many times a scheduled wake claimed the turn.
class _WakeHost extends _Host {
  int claims = 0;
  final _WakeTurnRoute _wakeTurnRoute = _WakeTurnRoute();

  @override
  _WakeTurnRoute get turnRoute => _wakeTurnRoute;

  @override
  bool claimOwnedAutomaticRetry() {
    claims++;
    return true;
  }

  @override
  bool turnCapabilityProfileMatchesRoute(String? providerId, String? modelId) =>
      true;

  @override
  void clearTurnCapabilityProfile() {}
}

class _SeedTurnRoute extends _WakeTurnRoute {
  @override
  ({String? providerId, String? model, String? baseUrl, String? apiKey})
  resolveTurnRouting() =>
      (providerId: 'provider-1', model: 'gpt-4o', baseUrl: null, apiKey: null);
}

class _SeedHost extends _WakeHost {
  final _SeedTurnRoute _seedRoute = _SeedTurnRoute();

  @override
  _SeedTurnRoute get turnRoute => _seedRoute;
}

/// A host with no durable owner, like a delegated tool run: the runner has no
/// work item, run or generation to claim a retry on.
class _OwnerlessHost extends _WakeHost {
  @override
  String? get authoritativeRunId => null;

  @override
  String? get authoritativeWorkItemId => null;

  @override
  int? get authoritativeGeneration => null;
}

/// Minimal bridge: returns the event envelope unchanged so the chain test reads
/// exactly the payload the local transport sends.
class _EnvelopeBridge extends SanadProtocolBridge {
  @override
  Map<String, dynamic> buildAgentEventEnvelope(CanonicalEvent canonicalEvent) {
    return {
      'event': canonicalEvent.type,
      'payload': canonicalEvent.payload,
      'session_id': canonicalEvent.sessionId,
    };
  }
}

/// Task 110 port guard (Task 116): RunnerRecoveryCoordinator presents a
/// provider-history projection rejection as one blocked local invalid request
/// and never fails over, retries, or touches the route or capability profile,
/// even when a ready failover candidate exists.
void main() {
  late AgentStateDatabase state;
  late RuntimeRecoveryService recovery;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    final repository = ProviderInstanceRepository.fromDatabase(state.db);
    final now = DateTime.utc(2026, 10, 21);
    for (final id in ['provider-1', 'provider-2']) {
      repository.createInstance(
        ProviderInstance(
          id: id,
          templateId: 'openai',
          displayName: id,
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }
    recovery = RuntimeRecoveryService(
      repository,
      ProviderRateLimiter(),
      autoFailoverEnabled: true,
    );
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
  });

  tearDown(() {
    getIt.reset();
    state.dispose();
  });

  test(
    'projection rejection is blocked with no failover or automatic retry',
    () async {
    final coordinator = RunnerRecoveryCoordinator(_Host());
    final failed = <String>{};

    try {
      await coordinator.handleRuntimeFailure(
        ProviderHistoryProjectionException(
          route: 'provider-1/gpt-4o',
          reasonCode: ProviderHistoryProjectionException.unpairedToolCall,
          affectedCount: 1,
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: failed,
      );
      fail('expected RuntimeTurnFailed');
    } on RuntimeTurnFailed catch (error) {
      final record = error.record;
      expect(record.reason, RuntimeFailureReason.invalidRequest);
        expect(
          record.title,
          'Conversation history not supported by this model',
        );
      expect(record.retryable, isFalse);
      expect(record.providerMessage, isNull);
      expect(record.actions, ['change_provider', 'retry']);
      expect(record.message, contains('provider-1'));
    }

    expect(failed, isEmpty, reason: 'no failover candidate was considered');
    expect(
      recovery.activeNotice('session-1'),
      isNull,
      reason: 'a closed turn leaves no blocked notice behind',
    );
    },
  );

  test(
    'a local FormatException is never a provider reason or provider words',
    () async {
      final coordinator = RunnerRecoveryCoordinator(_Host());

      try {
        await coordinator.handleRuntimeFailure(
          const FormatException(
            'Malformed arguments for Responses tool shell_execute.',
          ),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: true,
          failedProviderInstanceIds: <String>{},
        );
        fail('expected RuntimeRecoveryRequired');
      } on RuntimeRecoveryRequired catch (error) {
        expect(error.reason, RuntimeFailureReason.localRuntimeError);
      }

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.reason, RuntimeFailureReason.localRuntimeError);
      expect(
        notice.providerMessage,
        isNull,
        reason: 'a local exception is never shown as the provider words',
      );
      expect(notice.message, isNot(contains('Malformed arguments')));
    },
  );

  test(
    'a provider payload decode failure keeps its classification and retry',
    () async {
      final coordinator = RunnerRecoveryCoordinator(_Host());

      try {
        await coordinator.handleRuntimeFailure(
          ProviderPayloadDecodeException(
            const FormatException(
              'Unexpected character',
              '<html><body>Gateway Timeout</body></html>',
            ),
          ),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: true,
          failedProviderInstanceIds: <String>{},
        );
        fail('expected RuntimeRecoveryRequired');
      } on RuntimeRecoveryRequired catch (error) {
        expect(error.reason, RuntimeFailureReason.timeout);
      }

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.reason, RuntimeFailureReason.timeout);
      expect(
        coordinator.automaticRetryBudget(notice.reason),
        greaterThan(0),
        reason: 'an undecodable provider answer keeps its retry',
      );
      expect(
        notice.providerMessage,
        isNotNull,
        reason: 'the provider text stays available for classification',
      );
    },
  );

  test('a transport error keeps its class and retry', () async {
    final coordinator = RunnerRecoveryCoordinator(_Host());

    try {
      await coordinator.handleRuntimeFailure(
        const SocketException('Connection closed before full header'),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: true,
        failedProviderInstanceIds: <String>{},
      );
      fail('expected RuntimeRecoveryRequired');
    } on RuntimeRecoveryRequired catch (error) {
      expect(error.reason, RuntimeFailureReason.networkError);
    }

    final notice = recovery.activeNotice('session-1');
    expect(notice, isNotNull);
    expect(notice!.reason, RuntimeFailureReason.networkError);
    expect(coordinator.automaticRetryBudget(notice.reason), greaterThan(0));
  });

  test(
    'overflow probe follows auto-failover for a model-not-found failure',
    () async {
    final host = _FailoverHost();
    final coordinator = RunnerRecoveryCoordinator(host);

    final handled = await coordinator.debugTryOverflowCompactionRecovery(
      error: const LlmHttpException(
        statusCode: 404,
          body:
              '{"error":{"code":"model_not_found","message":"model not found"}}',
        headers: {},
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
    );

    expect(handled, isTrue, reason: 'failover continues on provider-2');
    expect(host.updatedProvider, 'provider-2');
    expect(host.turnRoute.rewrittenProvider, 'provider-2');
    expect(host.resolvedProvider, 'provider-2');
    },
  );

  test('a provider-unavailable failure fails over before parking', () async {
    final host = _FailoverHost();
    final coordinator = RunnerRecoveryCoordinator(host);
    final failed = <String>{};

    final handled = await coordinator.handleRuntimeFailure(
      const LlmHttpException(
        statusCode: 503,
        body:
            '{"error":{"type":"server_error","message":'
            '"Upstream request failed: Endpoint is unavailable."}}',
        headers: {},
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
      attempt: 0,
      streamStarted: false,
      failedProviderInstanceIds: failed,
    );

    expect(handled, isTrue);
    expect(host.updatedProvider, 'provider-2');
    expect(failed, contains('provider-1'));
  });

  group('automatic retry classification', () {
    /// The provider failure the coordinator classifies. `retry-after: 0` keeps
    /// the automatic wait at its jitter floor so the retry path is exercised
    /// without sleeping for the reason's fallback delay.
    LlmHttpException httpFailure(int statusCode, String body) =>
        LlmHttpException(
          statusCode: statusCode,
          body: body,
          headers: const {'retry-after': '0'},
          operation: 'chat.completions',
        );

    test(
      'a retryable timeout with budget left is published as waiting, not blocked',
      () async {
        final coordinator = RunnerRecoveryCoordinator(_RetryHost());

        final handled = await coordinator.handleRuntimeFailure(
          httpFailure(504, 'gateway timeout'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: false,
          failedProviderInstanceIds: <String>{'provider-2'},
        );

        expect(handled, isTrue, reason: 'the turn continues on the same route');
        final notice = recovery.activeNotice('session-1');
        expect(notice, isNotNull);
        // The retry completed, so the recovery state is the transient resume…
        expect(notice!.status, RuntimeNoticeStatus.resuming);
        // …and the attempt it just spent is published, not inferred from prose.
        expect(notice.reason, RuntimeFailureReason.unknown);
      },
    );

    test(
      'the notice during the automatic wait is waiting with the attempt counters',
      () async {
        final coordinator = RunnerRecoveryCoordinator(_RetryHost());
        final notices = <RuntimeNotice>[];
        final waitingActions = <RuntimeNoticeAction>[];
        recovery.attachNoticeSink((payload) {
          if (payload['status'] == 'waiting') {
            waitingActions.addAll(recovery.activeNotice('session-1')!.actions);
          }
          notices.add(
            RuntimeNotice(
              sessionId: payload['session_id'] as String,
              status: RuntimeNoticeStatus.values.byName(
                payload['status'] as String,
              ),
              reason: RuntimeFailureReason.values.byName(
                payload['reason'] as String,
              ),
              title: payload['title'] as String,
              message: payload['message'] as String,
              retryAttempt: payload['retry_attempt'] as int?,
              retryBudget: payload['retry_budget'] as int?,
              providerMessage: payload['provider_message'] as String?,
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
        });

        await coordinator.handleRuntimeFailure(
          httpFailure(504, 'gateway timeout'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: false,
          failedProviderInstanceIds: <String>{'provider-2'},
        );

        final waiting = notices.firstWhere(
          (notice) => notice.status == RuntimeNoticeStatus.waiting,
        );
        expect(waiting.retryAttempt, 1);
        expect(waiting.retryBudget, 5);
        expect(
          waiting.isAutomaticRetryPending,
          isTrue,
          reason:
              'attempt 1 of 5 is scheduled, so the turn must not read as stopped',
        );
        expect(waiting.message, contains('Retrying automatically'));
        expect(
          waiting.providerMessage,
          isNotNull,
          reason:
              'the Client needs the body without the English retry sentence',
        );
        expect(waiting.message, startsWith(waiting.providerMessage!));
        expect(
          waiting.providerMessage,
          isNot(contains('Retrying automatically')),
        );
        expect(
          waitingActions,
          isNot(contains(RuntimeNoticeAction.retry)),
          reason:
              'an automatic attempt is scheduled, so a manual Retry would '
              'target a request that is about to run again on its own',
        );
      },
    );

    test('an overloaded automatic wait offers no manual Retry', () async {
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());
      final emitted = <(RuntimeNoticeStatus, List<RuntimeNoticeAction>)>[];
      recovery.attachNoticeSink((payload) {
        final active = recovery.activeNotice('session-1');
        if (active != null) emitted.add((active.status, active.actions));
      });

      await coordinator.handleRuntimeFailure(
        httpFailure(503, 'provider overloaded'),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: <String>{'provider-2'},
      );

      final waiting = emitted.firstWhere(
        (entry) => entry.$1 == RuntimeNoticeStatus.waiting,
      );
      expect(
        waiting.$2,
        isNot(contains(RuntimeNoticeAction.retry)),
        reason:
            'the overloaded wait owns the next attempt, so the notice offers '
            'Stop and Change provider only',
      );
      expect(waiting.$2, contains(RuntimeNoticeAction.stop));
      expect(waiting.$2, contains(RuntimeNoticeAction.changeProvider));
    });

    test(
      'an exhausted retry budget parks the turn with RuntimeRecoveryRequired',
      () async {
        final coordinator = RunnerRecoveryCoordinator(_RetryHost());

        await expectLater(
          coordinator.handleRuntimeFailure(
            httpFailure(504, 'gateway timeout'),
            providerInstanceId: 'provider-1',
            modelId: 'gpt-4o',
            // The timeout ladder is 5 retries, so this call is the sixth failure.
            attempt: 5,
            streamStarted: false,
            failedProviderInstanceIds: <String>{'provider-2'},
          ),
          throwsA(isA<RuntimeRecoveryRequired>()),
        );

        final notice = recovery.activeNotice('session-1');
        expect(
          notice,
          isNotNull,
          reason: 'the turn stays parked with its recovery notice',
        );
        expect(notice!.status, RuntimeNoticeStatus.blocked);
        expect(notice.reason, RuntimeFailureReason.timeout);
        expect(notice.message, contains('gave up after 5 attempts'));
        expect(notice.requestId, 'turn-1');
        expect(notice.actions, contains(RuntimeNoticeAction.stop));
        expect(notice.actions, contains(RuntimeNoticeAction.retry));
      },
    );

    test(
      'a non-retryable failure parks the turn instead of closing it',
        () async {
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());

      await expectLater(
        coordinator.handleRuntimeFailure(
          httpFailure(401, 'Invalid API key'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: false,
          failedProviderInstanceIds: <String>{},
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.status, RuntimeNoticeStatus.blocked);
      expect(notice.reason, RuntimeFailureReason.auth);
      expect(notice.message, contains('Invalid API key'));
      expect(
        notice.actions,
        contains(RuntimeNoticeAction.retry),
        reason: 'O3: Retry is always shown while the conversation is blocked',
      );
      },
    );

    test(
      'a terminal overload after streaming parks blocked with no deadline',
        () async {
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());

      await expectLater(
        coordinator.handleRuntimeFailure(
          httpFailure(503, 'provider overloaded'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: true,
          failedProviderInstanceIds: <String>{},
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(
        notice!.status,
        RuntimeNoticeStatus.blocked,
        reason: 'no automatic attempt is owned, so the failure is parked',
      );
      expect(
        notice.resumeAt,
        isNull,
        reason: 'a parked failure promises no deadline',
      );
      expect(notice.isAutomaticRetryPending, isFalse);
      expect(notice.actions, contains(RuntimeNoticeAction.retry));
      },
    );

    test('a bare provider 500 parks the turn with Retry', () async {
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());
      await expectLater(
        coordinator.handleRuntimeFailure(
          httpFailure(500, 'internal server error'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          // The provider-unavailable ladder is 5 retries, so this is the sixth failure.
          attempt: 5,
          streamStarted: false,
          failedProviderInstanceIds: <String>{'provider-2'},
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.status, RuntimeNoticeStatus.blocked);
      expect(notice.reason, RuntimeFailureReason.providerUnavailable);
      expect(notice.actions, contains(RuntimeNoticeAction.retry));
    });

    test('an invalid request parks the turn and still shows Retry', () async {
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());

      await expectLater(
        coordinator.handleRuntimeFailure(
          httpFailure(400, 'bad request'),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: false,
          failedProviderInstanceIds: <String>{'provider-2'},
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final notice = recovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.status, RuntimeNoticeStatus.blocked);
      expect(notice.reason, RuntimeFailureReason.invalidRequest);
      expect(
        notice.actions,
        contains(RuntimeNoticeAction.retry),
        reason: 'O3: Retry presence is a rule, not a reason side effect',
      );
      expect(notice.actions, contains(RuntimeNoticeAction.stop));
    });

    test(
      'a usage-window wall with no trusted reset is blocked honestly',
        () async {
      // A sole instance with auto-failover disabled: the wall is presented,
      // not routed away.
      final isolatedState = AgentStateDatabase.inMemory();
      addTearDown(isolatedState.dispose);
      final providerRepo = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      final now = DateTime.utc(2026, 10, 21);
      providerRepo.createInstance(
        ProviderInstance(
          id: 'provider-1',
          templateId: 'openai',
          displayName: 'provider-1',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final isolatedRecovery = RuntimeRecoveryService(
        providerRepo,
        ProviderRateLimiter(),
        autoFailoverEnabled: false,
      );
      getIt.unregister<RuntimeRecoveryService>();
      getIt.registerSingleton<RuntimeRecoveryService>(isolatedRecovery);
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());

      await expectLater(
        coordinator.handleRuntimeFailure(
          // A zero throttle header alone never makes a closed usage window
          // temporary, and no fabricated deadline is published.
          httpFailure(429, _usageWindowPayloadNoReset),
          providerInstanceId: 'provider-1',
          modelId: 'gpt-4o',
          attempt: 0,
          streamStarted: false,
          failedProviderInstanceIds: <String>{},
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      final notice = isolatedRecovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.status, RuntimeNoticeStatus.blocked);
      expect(notice.reason, RuntimeFailureReason.billing);
      expect(notice.resumeAt, isNull, reason: 'no fabricated deadline');
      expect(notice.message, contains('reset time is unavailable'));
      expect(notice.isAutomaticRetryPending, isFalse);
      },
    );

    test(
      'a structured usage-limit 429 with no reset and no hint is a billing wall',
      () async {
        final isolatedState = AgentStateDatabase.inMemory();
        addTearDown(isolatedState.dispose);
        final providerRepo = ProviderInstanceRepository.fromDatabase(
          isolatedState.db,
        );
        final now = DateTime.utc(2026, 12, 17, 12);
        providerRepo.createInstance(
          ProviderInstance(
            id: 'provider-1',
            templateId: 'openai',
            displayName: 'provider-1',
            protocol: ProviderProtocol.openaiCompatible,
            authMethod: ProviderAuthMethod.apiKey,
            defaultModel: 'gpt-4o',
            status: InstanceStatus.ready,
            createdAt: now,
            updatedAt: now,
          ),
        );
        final isolatedRecovery = RuntimeRecoveryService(
          providerRepo,
          ProviderRateLimiter(),
          autoFailoverEnabled: false,
        );
        getIt.unregister<RuntimeRecoveryService>();
        getIt.registerSingleton<RuntimeRecoveryService>(isolatedRecovery);
        final coordinator = RunnerRecoveryCoordinator(_RetryHost());

        await expectLater(
          coordinator.handleRuntimeFailure(
            LlmHttpException(
              statusCode: 429,
              body: _usageWindowPayloadNoReset,
              headers: const {},
              operation: 'codex.responses',
            ),
            providerInstanceId: 'provider-1',
            modelId: 'gpt-4o',
            attempt: 0,
            streamStarted: false,
            failedProviderInstanceIds: <String>{},
          ),
          throwsA(isA<RuntimeRecoveryRequired>()),
        );

        final notice = isolatedRecovery.activeNotice('session-1');
        expect(notice, isNotNull);
        expect(notice!.status, RuntimeNoticeStatus.blocked);
        expect(notice.reason, RuntimeFailureReason.billing);
        expect(notice.resumeAt, isNull, reason: 'no fabricated deadline');
        expect(notice.message, contains('reset time is unavailable'));
        expect(notice.isAutomaticRetryPending, isFalse);
      },
    );

    test(
      'a trusted usage window waits exactly for its reset deadline',
      () async {
      final isolatedState = AgentStateDatabase.inMemory();
      addTearDown(isolatedState.dispose);
      final providerRepo = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      final now = DateTime.utc(2026, 12, 17, 12);
      providerRepo.createInstance(
        ProviderInstance(
          id: 'provider-1',
          templateId: 'openai',
          displayName: 'provider-1',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
      var clock = now;
      final limiter = ProviderRateLimiter(
        now: () => clock,
        holdRepository: ProviderDispatchHoldRepository(
          isolatedState.db,
          now: () => clock,
        ),
      );
      final timers = <_RecordingWaitTimer>[];
        final isolatedRecovery =
            RuntimeRecoveryService(
        providerRepo,
        limiter,
        autoFailoverEnabled: false,
        now: () => clock,
        scheduleTimer: (delay, callback) {
          final timer = _RecordingWaitTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
            )..attachPersistedState(
              PersistedRuntimeStateRepository(isolatedState.db),
            );
      getIt.unregister<RuntimeRecoveryService>();
      getIt.registerSingleton<RuntimeRecoveryService>(isolatedRecovery);
      final coordinator = RunnerRecoveryCoordinator(_RetryHost());

      // A fresh relative reset in the evidenced envelope.
      const body =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_in_seconds":6593}}';
      final future = coordinator.handleRuntimeFailure(
        LlmHttpException(
          statusCode: 429,
          body: body,
          headers: const {},
          operation: 'codex.responses',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: <String>{},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final notice = isolatedRecovery.activeNotice('session-1');
      expect(notice, isNotNull);
      expect(notice!.status, RuntimeNoticeStatus.waiting);
      expect(notice.reason, RuntimeFailureReason.rateLimit);
      expect(notice.waitKind, RuntimeNotice.waitKindUsageWindowReset);
      expect(
        notice.resumeAt!.difference(notice.createdAt),
        const Duration(seconds: 6593),
      );
      expect(
        timers.single.duration,
        const Duration(seconds: 6593),
        reason: 'one exact scheduled retry, never a short cadence',
      );
      expect(
        notice.resumeAt!.toUtc(),
        limiter.activeHold('provider-1') == null
            ? null
            : clock.add(limiter.activeHold('provider-1')!),
        reason: 'the provider hold names the same deadline as the notice',
      );

      isolatedRecovery.abort('session-1');
      await expectLater(future, throwsA(isA<Object>()));
      },
    );

    /// 2026-11-09: a provider 429 produced a live Client banner
    /// (`retrying automatically in 30s (attempt 1 of 3)`) while
    /// `sanad session show --json` reported `runtime_notice: null`. The chain
    /// below is the defect in one flow: the fake provider response the
    /// coordinator classifies, the durable row it writes, the history
    /// projection a re-attached reader sees, and the classification both
    /// `session show` and `session retry` derive from it. No network is used
    /// and no retry is slept through: `retry-after: 0` keeps the wait at its
    /// jitter floor.
    test('a provider 429 reaches session show as a scheduled rate-limit '
        'retry', () async {
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      // The reported turn had no failover route it was allowed to take, so the
      // daemon's only option was the scheduled retry on the same provider. That
      // is what makes this the same-route path rather than an auto-failover.
      final providers = ProviderInstanceRepository.fromDatabase(state.db);
      final spare = providers.findById('provider-2');
      expect(spare, isNotNull);
      providers.update(spare!.copyWith(allowAutoFailover: false));

      final tempHome = Directory.systemTemp.createTempSync('sanad_429_chain_');
      setSanadHomeOverride(tempHome.path);
      GetIt.I.registerSingleton<AgentStateDatabase>(state);
      SessionManager.resetForTesting();
      final sessions = SessionManager();
      addTearDown(() {
        SessionManager.resetForTesting();
        if (GetIt.I.isRegistered<AgentStateDatabase>()) {
          GetIt.I.unregister<AgentStateDatabase>();
        }
        setSanadHomeOverride(null);
        tempHome.deleteSync(recursive: true);
      });
      final sessionId = sessions.createSession('gpt-4o').sessionId;

      // The durable owner the daemon holds for the turn it is about to fail: a
      // work item in the waiting state, so the projection is not read as an
      // ended turn while the retry is scheduled.
      persisted.executionState.enqueueWorkItem(
        workItemId: 'wi-$sessionId',
        sessionId: sessionId,
        requestId: 'turn-1',
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        state: SessionWorkState.waiting,
      );

      /// The history projection `session show --json` reads for this session.
      Map<String, dynamic> historyProjection() {
        final envelope =
            SessionQueryHandler(
              sessionManager: sessions,
              bridge: _EnvelopeBridge(),
              persistedState: persisted,
            ).buildHistoryEnvelope(
              CanonicalEvent(
                type: CanonicalEventTypes.getSessionHistory,
                sessionId: sessionId,
                payload: const {'request_id': 'history-tail'},
              ),
            );
        return Map<String, dynamic>.from(envelope['payload'] as Map);
      }

      recovery.attachPersistedState(persisted);
      final noticePayloads = <Map<String, dynamic>>[];
      final persistedAtPublish = <Map<String, dynamic>>[];
      // The projection a reader gets at the exact moment the daemon publishes
      // the scheduled wait — the instant the live Client rendered
      // `retrying automatically in 30s (attempt 1 of 3)` while `session show`
      // reported `runtime_notice: null`.
      Map<String, dynamic>? projectionAtWait;
      recovery.attachNoticeSink((payload) {
        noticePayloads.add(Map<String, dynamic>.from(payload));
        // `_emit` mirrors the notice before it publishes, so the row read here
        // is the durable state a reader sees at the same instant.
        final row = persisted.findNotice(sessionId);
        persistedAtPublish.add(<String, dynamic>{
          'status': row?.status,
          'reason': row?.reason,
          'retry_attempt': row?.retryAttempt,
          'retry_budget': row?.retryBudget,
          'has_resume_at': row?.resumeAt != null,
        });
        if (payload['status'] == 'waiting' && projectionAtWait == null) {
          projectionAtWait = historyProjection();
        }
      });

      // The 429 OpenCodeGo returned for the reported turn: a capacity rejection
      // the classifier reads as an upstream rate limit, whose automatic budget
      // is 3.
      await RunnerRecoveryCoordinator(
        _ChainHost(sessionId),
      ).handleRuntimeFailure(
        httpFailure(
          429,
          'Too many requests to the upstream provider. Rate limit reached.',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: <String>{},
      );

      final waiting = noticePayloads.firstWhere(
        (payload) => payload['status'] == 'waiting',
      );
      expect(waiting['reason'], 'upstream_rate_limit');
      expect(waiting['retry_attempt'], 1);
      expect(waiting['retry_budget'], 3);
      expect(waiting['resume_at'], isNotNull);

      final rowWhileWaiting =
          persistedAtPublish[noticePayloads.indexOf(waiting)];
      expect(rowWhileWaiting['status'], 'waiting');
      expect(
        rowWhileWaiting['retry_attempt'],
        1,
        reason: 'a restart must not lose the attempt the daemon published',
      );
      expect(rowWhileWaiting['retry_budget'], 3);
      expect(rowWhileWaiting['has_resume_at'], isTrue);

      // What `session show --json` answered while the daemon waited: the notice
      // the live broadcast had, with the counters, and the classification both
      // `session show` and `session retry` derive from it.
      final atWait = projectionAtWait;
      expect(atWait, isNotNull, reason: 'the projection is read at the wait');
      final notice = Map<String, dynamic>.from(
        atWait!['runtime_notice'] as Map,
      );
      expect(notice['status'], 'waiting');
      expect(notice['reason'], 'upstream_rate_limit');
      expect(notice['retry_attempt'], 1);
      expect(notice['retry_budget'], 3);
      expect(
        (notice['actions'] as List),
        containsAll(<String>['stop', 'change_provider']),
        reason:
            'the scheduled attempt owns the request, so no manual Retry is '
            'offered while it waits',
      );
      expect((notice['actions'] as List), isNot(contains('retry')));

      final retry = RuntimeRetryState.fromProjection(atWait);
      expect(retry.executionState, 'waiting');
      expect(retry.isAutoRetrying, isTrue);
      expect(retry.retryLabel, 'retrying (1/3)');
      expect(retry.reason, 'upstream_rate_limit');

      // A reader that arrives after the retry started still sees a recovery in
      // progress rather than a stopped turn.
      final after = persisted.findNotice(sessionId);
      expect(after, isNotNull);
      expect(
        RuntimeRetryState.fromProjection(historyProjection()).isAutoRetrying,
        isTrue,
        reason: 'a retry in flight is never reported as a stopped turn',
      );
    });
  });

  group('provider-primary notice copy', () {
    test(
      'the provider message is the notice text without a generic prefix',
      () {
      final coordinator = RunnerRecoveryCoordinator(_Host());
      final message = coordinator.buildNoticeMessage(
        RuntimeFailureReason.providerUnavailable,
        'Upstream request failed: Endpoint is unavailable.',
        'provider-1',
      );
      expect(message, 'Upstream request failed: Endpoint is unavailable.');
      expect(message, isNot(contains('Provider response:')));
      expect(message, isNot(contains('temporarily unavailable')));
      },
    );

    test('the generic sentence is used only when the provider sent none', () {
      final coordinator = RunnerRecoveryCoordinator(_Host());
      final generic = coordinator.buildNoticeMessage(
        RuntimeFailureReason.invalidRequest,
        null,
        'provider-1',
      );
      expect(generic, contains('request format'));
      expect(
        coordinator.buildNoticeMessage(
          RuntimeFailureReason.invalidRequest,
          '   ',
          'provider-1',
        ),
        generic,
      );
    });

    test('the provider message is redacted and bounded', () {
      final coordinator = RunnerRecoveryCoordinator(_Host());
      final message = coordinator.buildNoticeMessage(
        RuntimeFailureReason.providerUnavailable,
        'failed with key sk-proj-AbCdEf1234567890XYZ',
        'provider-1',
      );
      expect(message, isNot(contains('sk-proj-AbCdEf1234567890XYZ')));
      expect(message, contains('sk-***'));
    });
  });

  group('automaticRetryNote', () {
    late RunnerRecoveryCoordinator coordinator;

    setUp(() => coordinator = RunnerRecoveryCoordinator(_Host()));

    test('states that the automatic budget gave up', () {
      final note = coordinator.automaticRetryNote(
        attempt: 1,
        budget: 1,
        streamStarted: false,
      );
      expect(note, contains('gave up after 1 attempt'));
      expect(note, contains('retry manually'));

      expect(
        coordinator.automaticRetryNote(
          attempt: 3,
          budget: 3,
          streamStarted: false,
        ),
        contains('gave up after 3 attempts'),
      );
    });

    test('states that streaming output blocked the automatic retry', () {
      expect(
        coordinator.automaticRetryNote(
          attempt: 0,
          budget: 1,
          streamStarted: true,
        ),
        contains('already started streaming'),
      );
    });

    test(
      'stays silent for a retry that is still available or never eligible',
      () {
        expect(
          coordinator.automaticRetryNote(
            attempt: 0,
            budget: 1,
            streamStarted: false,
          ),
          isEmpty,
          reason: 'a retry is still scheduled, so nothing is exhausted yet',
        );
        expect(
          coordinator.automaticRetryNote(
            attempt: 0,
            budget: 0,
            streamStarted: false,
          ),
          isEmpty,
          reason: 'a failure that is never retried needs no explanation',
        );
      },
    );
  });

  group('G4 canonical provider reset deadline', () {
    late AgentStateDatabase isolatedState;
    late ProviderRateLimiter limiter;
    late RuntimeRecoveryService isolatedRecovery;
    late DateTime clock;
    late List<_RecordingWaitTimer> timers;

    const body =
        '{"error":{"type":"usage_limit_reached","resets_in_seconds":6593}}';

    setUp(() {
      isolatedState = AgentStateDatabase.inMemory();
      final providerRepo = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      clock = DateTime.utc(2026, 12, 17, 12);
      providerRepo.createInstance(
        ProviderInstance(
          id: 'provider-1',
          templateId: 'openai',
          displayName: 'provider-1',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: clock,
          updatedAt: clock,
        ),
      );
      limiter = ProviderRateLimiter(
        now: () => clock,
        holdRepository: ProviderDispatchHoldRepository(
          isolatedState.db,
          now: () => clock,
        ),
      );
      timers = <_RecordingWaitTimer>[];
      isolatedRecovery =
          RuntimeRecoveryService(
        providerRepo,
        limiter,
        autoFailoverEnabled: false,
        now: () => clock,
        scheduleTimer: (delay, callback) {
          final timer = _RecordingWaitTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
          )..attachPersistedState(
            PersistedRuntimeStateRepository(isolatedState.db),
          );
      getIt.unregister<RuntimeRecoveryService>();
      getIt.registerSingleton<RuntimeRecoveryService>(isolatedRecovery);
    });

    tearDown(() {
      getIt.reset();
      isolatedState.dispose();
    });

    Future<bool> failWithEnvelope(_WakeHost host) {
      return RunnerRecoveryCoordinator(host).handleRuntimeFailure(
        LlmHttpException(
          statusCode: 429,
          body: body,
          headers: const {},
          operation: 'codex.responses',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: <String>{},
      );
    }

    test(
      'a shorter reset publishes and waits for the effective stored hold',
        () async {
      final stored = clock.add(const Duration(seconds: 7000));
      limiter.recordUsageHoldUntil('provider-1', stored);
      final host = _WakeHost();
      final future = failWithEnvelope(host);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final notice = isolatedRecovery.activeNotice('session-1');
      expect(notice!.resumeAt!.toUtc(), stored);
      expect(
        timers.single.duration,
        const Duration(seconds: 7000),
        reason: 'the scheduled retry names the effective hold instant',
      );
      expect(limiter.usageHoldUntil('provider-1'), stored);
      isolatedRecovery.abort('session-1');
      await expectLater(future, throwsA(isA<Object>()));
      },
    );

    test(
      'a wait that fires before its UTC deadline never claims the turn',
        () async {
      final host = _WakeHost();
      final future = failWithEnvelope(host);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(timers.length, 1);

      clock = clock.add(const Duration(seconds: 6000));
      timers.single.fire();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(host.claims, 0, reason: 'the UTC deadline has not elapsed');
      expect(timers.length, 2);
      expect(timers.last.duration, const Duration(seconds: 593));

      clock = clock.add(const Duration(seconds: 593));
      timers.last.fire();
      expect(await future, isTrue);
      expect(host.claims, 1, reason: 'claimed exactly once at the deadline');
      },
    );

    test(
      'a trusted reset after streaming starts is terminal, not a retry',
        () async {
      final host = _WakeHost();
      final future = RunnerRecoveryCoordinator(host).handleRuntimeFailure(
        LlmHttpException(
          statusCode: 429,
          body: body,
          headers: const {},
          operation: 'codex.responses',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: true,
        failedProviderInstanceIds: <String>{},
      );
      await expectLater(future, throwsA(isA<RuntimeRecoveryRequired>()));

      final notice = isolatedRecovery.activeNotice('session-1');
      expect(notice!.status, RuntimeNoticeStatus.blocked);
      expect(
        notice.resumeAt,
        isNull,
          reason:
              'no automatic attempt owns the turn, so no deadline is promised',
      );
      expect(notice.waitKind, isNull);
      expect(notice.isAutomaticRetryPending, isFalse);
        expect(
          timers,
          isEmpty,
          reason: 'no retry timer exists for this notice',
        );
      },
    );

    test(
      'the scheduled usage-window notice has no relative seconds copy',
        () async {
      final host = _WakeHost();
      final future = failWithEnvelope(host);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final notice = isolatedRecovery.activeNotice('session-1');
      expect(notice!.status, RuntimeNoticeStatus.waiting);
      expect(notice.waitKind, RuntimeNotice.waitKindUsageWindowReset);
      expect(
        notice.message,
        isNot(contains('Retrying automatically in')),
        reason: 'a usage reset is shown as an absolute time, not a countdown',
      );
      isolatedRecovery.abort('session-1');
      await expectLater(future, throwsA(isA<Object>()));
      },
    );

    test(
      'a hold extension publishes the deadline to the live wait at once',
        () async {
      final host = _WakeHost();
      final future = failWithEnvelope(host);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      clock = clock.add(const Duration(seconds: 6593));
      final extended = clock.add(const Duration(seconds: 300));
      // Another session records the later hold through the owning service.
      isolatedRecovery.recordUsageHoldUntil('provider-1', extended);

      // The visible and persisted deadline move the moment the hold extends,
      // while the old timer is still pending.
      expect(
        isolatedRecovery.activeNotice('session-1')!.resumeAt!.toUtc(),
        extended,
      );
        final row = PersistedRuntimeStateRepository(
          isolatedState.db,
        ).findNotice('session-1');
      expect(DateTime.parse(row!.resumeAt!).toUtc(), extended);
      expect(timers.length, 1, reason: 'the old timer is still pending');

      timers.single.fire();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(host.claims, 0, reason: 'the provider hold was extended');
      expect(timers.last.duration, const Duration(seconds: 300));

      clock = extended;
      timers.last.fire();
      expect(await future, isTrue);
      expect(host.claims, 1);
      },
    );

    test(
      'a hold extension updates every matching live wait at that moment',
        () async {
      final repository = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      repository.createInstance(
        ProviderInstance(
          id: 'provider-2',
          templateId: 'openai',
          displayName: 'provider-2',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: clock,
          updatedAt: clock,
        ),
      );
      final initial = clock.add(const Duration(seconds: 50));
      void wait(String sessionId, String providerId, String runId) {
        isolatedRecovery.reportFailure(
          sessionId: sessionId,
          reason: RuntimeFailureReason.rateLimit,
          providerInstanceId: providerId,
          requestId: 'req-$sessionId',
          runId: runId,
          retryAfter: const Duration(seconds: 50),
          resumeAt: initial,
          waitKind: RuntimeNotice.waitKindUsageWindowReset,
          automaticRetryScheduled: true,
          retryAttempt: 1,
          retryBudget: 3,
        );
      }

      wait('session-w1', 'provider-1', 'run-1');
      wait('session-w2', 'provider-1', 'run-2');
      wait('session-other', 'provider-2', 'run-3');

      final extended = clock.add(const Duration(seconds: 300));
      isolatedRecovery.recordUsageHoldUntil('provider-1', extended);

      final repo = PersistedRuntimeStateRepository(isolatedState.db);
      for (final sessionId in ['session-w1', 'session-w2']) {
        expect(
          isolatedRecovery.activeNotice(sessionId)!.resumeAt!.toUtc(),
          extended,
          reason: 'matching live wait $sessionId adopts the extension',
        );
        final row = repo.findNotice(sessionId);
        expect(DateTime.parse(row!.resumeAt!).toUtc(), extended);
      }
      expect(
        isolatedRecovery.activeNotice('session-other')!.resumeAt!.toUtc(),
        initial,
        reason: 'a wait on another provider is untouched',
      );
      },
    );
  });

  group('automatic retry ladder', () {
    late AgentStateDatabase isolatedState;
    late RuntimeRecoveryService isolatedRecovery;
    late DateTime clock;
    late List<_RecordingWaitTimer> timers;

    const overloadBody =
        '{"error":{"type":"server_error","message":"provider overloaded"}}';

    setUp(() {
      isolatedState = AgentStateDatabase.inMemory();
      final providerRepo = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      clock = DateTime.utc(2026, 12, 22, 12);
      providerRepo.createInstance(
        ProviderInstance(
          id: 'provider-1',
          templateId: 'openai',
          displayName: 'provider-1',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: clock,
          updatedAt: clock,
        ),
      );
      timers = <_RecordingWaitTimer>[];
      isolatedRecovery =
          RuntimeRecoveryService(
        providerRepo,
        ProviderRateLimiter(),
        autoFailoverEnabled: false,
        now: () => clock,
        scheduleTimer: (delay, callback) {
          final timer = _RecordingWaitTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      )..attachPersistedState(
          PersistedRuntimeStateRepository(isolatedState.db),
        );
      getIt.unregister<RuntimeRecoveryService>();
      getIt.registerSingleton<RuntimeRecoveryService>(isolatedRecovery);
    });

    tearDown(() {
      getIt.reset();
      isolatedState.dispose();
    });

    Future<bool> fail(
      _WakeHost host, {
      RunnerRecoveryCoordinator? through,
      int attempt = 0,
      int statusCode = 503,
      String body = overloadBody,
      Map<String, String> headers = const {},
    }) => (through ?? RunnerRecoveryCoordinator(host)).handleRuntimeFailure(
      LlmHttpException(
        statusCode: statusCode,
        body: body,
        headers: headers,
        operation: 'chat.completions',
      ),
      providerInstanceId: 'provider-1',
      modelId: 'gpt-4o',
      attempt: attempt,
      streamStarted: false,
      failedProviderInstanceIds: <String>{},
    );

    test('temporary failures retry at 15/30/60/60/60 and then stop', () async {
      final host = _WakeHost();
      const expected = [
        Duration(seconds: 15),
        Duration(seconds: 30),
        Duration(seconds: 60),
        Duration(seconds: 60),
        Duration(seconds: 60),
      ];

      for (var attempt = 0; attempt < expected.length; attempt++) {
        final future = fail(host, attempt: attempt);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final notice = isolatedRecovery.activeNotice('session-1')!;
        expect(notice.status, RuntimeNoticeStatus.waiting);
        expect(
          notice.retryAttempt,
          attempt + 1,
          reason: 'the card counts received retries, never the first request',
        );
        expect(notice.retryBudget, 5);
        expect(
          timers.last.duration,
          expected[attempt],
          reason: 'exact ladder delay, no jitter',
        );

        timers.last.fire();
        expect(await future, isTrue);
      }

      await expectLater(
        fail(host, attempt: 5),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      final terminal = isolatedRecovery.activeNotice('session-1')!;
      expect(terminal.status, RuntimeNoticeStatus.blocked);
      expect(terminal.retryAttempt, 5);
      expect(terminal.retryBudget, 5);
      expect(terminal.actions, contains(RuntimeNoticeAction.retry));
      expect(timers.length, expected.length, reason: 'no sixth wait');
      expect(host.claims, expected.length);
    });

    test('a permanent failure schedules nothing', () async {
      final host = _WakeHost();

      await expectLater(
        fail(host, statusCode: 401, body: 'Invalid API key'),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      expect(timers, isEmpty);
      expect(
        isolatedRecovery.activeNotice('session-1')!.status,
        RuntimeNoticeStatus.blocked,
      );
    });

    test('an unavailable model retries once and then parks', () async {
      final host = _WakeHost();
      const body =
          '{"error":{"code":"model_not_found","message":"model not found"}}';

      final future = fail(host, statusCode: 404, body: body);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final waiting = isolatedRecovery.activeNotice('session-1')!;
      expect(waiting.status, RuntimeNoticeStatus.waiting);
      expect(waiting.retryAttempt, 1);
      expect(waiting.retryBudget, 1);
      timers.single.fire();
      expect(await future, isTrue);

      await expectLater(
        fail(host, attempt: 1, statusCode: 404, body: body),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      final terminal = isolatedRecovery.activeNotice('session-1')!;
      expect(terminal.status, RuntimeNoticeStatus.blocked);
      expect(terminal.actions, contains(RuntimeNoticeAction.changeProvider));
      expect(terminal.actions, contains(RuntimeNoticeAction.retry));
      expect(timers.length, 1, reason: 'only the single automatic retry');
    });

    test(
      'model_unavailable retries once with provider text, then parks',
      () async {
      final host = _WakeHost();
      const body =
          '{"error":{"type":"server_error","message":'
          '"Upstream request failed: Model is unavailable."}}';

      final future = fail(host, statusCode: 400, body: body);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final waiting = isolatedRecovery.activeNotice('session-1')!;
      expect(waiting.status, RuntimeNoticeStatus.waiting);
      expect(waiting.reason, RuntimeFailureReason.modelUnavailable);
      expect(waiting.retryAttempt, 1);
      expect(waiting.retryBudget, 1);
      expect(
        waiting.providerMessage,
        'Upstream request failed: Model is unavailable.',
      );
      expect(waiting.actions, contains(RuntimeNoticeAction.changeProvider));
      expect(waiting.actions, isNot(contains(RuntimeNoticeAction.retry)));
      timers.single.fire();
      expect(await future, isTrue);

      await expectLater(
        fail(host, attempt: 1, statusCode: 400, body: body),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      final terminal = isolatedRecovery.activeNotice('session-1')!;
      expect(terminal.status, RuntimeNoticeStatus.blocked);
      expect(terminal.reason, RuntimeFailureReason.modelUnavailable);
      expect(terminal.retryAttempt, 1);
      expect(terminal.retryBudget, 1);
      expect(
        terminal.providerMessage,
        'Upstream request failed: Model is unavailable.',
      );
      expect(terminal.actions, [
        RuntimeNoticeAction.stop,
        RuntimeNoticeAction.changeProvider,
        RuntimeNoticeAction.retry,
      ]);
      expect(timers.length, 1, reason: 'only the single automatic retry');
      },
    );

    test(
      'model_unavailable fails over before retrying when a candidate exists',
      () async {
      final repository = ProviderInstanceRepository.fromDatabase(
        isolatedState.db,
      );
      repository.createInstance(
        ProviderInstance(
          id: 'provider-2',
          templateId: 'openai',
          displayName: 'provider-2',
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'gpt-4o',
          status: InstanceStatus.ready,
          createdAt: clock,
          updatedAt: clock,
        ),
      );
      final failoverRecovery = RuntimeRecoveryService(
        repository,
        ProviderRateLimiter(),
        autoFailoverEnabled: true,
        now: () => clock,
        scheduleTimer: (delay, callback) {
          final timer = _RecordingWaitTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      );
      getIt.unregister<RuntimeRecoveryService>();
      getIt.registerSingleton<RuntimeRecoveryService>(failoverRecovery);

      final host = _FailoverHost();
      final failed = <String>{};
        final handled = await RunnerRecoveryCoordinator(host)
            .handleRuntimeFailure(
        const LlmHttpException(
          statusCode: 400,
          body:
              '{"error":{"type":"server_error","message":'
              '"Upstream request failed: Model is unavailable."}}',
          headers: {},
          operation: 'chat.completions',
        ),
        providerInstanceId: 'provider-1',
        modelId: 'gpt-4o',
        attempt: 0,
        streamStarted: false,
        failedProviderInstanceIds: failed,
      );

      expect(handled, isTrue);
      expect(host.updatedProvider, 'provider-2');
      expect(failed, contains('provider-1'));
      expect(timers, isEmpty, reason: 'failover ran before any retry wait');
      },
    );

    test('a usage-window wait keeps its own bound', () async {
      isolatedRecovery.reportFailure(
        sessionId: 'session-1',
        reason: RuntimeFailureReason.rateLimit,
        providerInstanceId: 'provider-1',
        requestId: 'turn-1',
        runId: 'run-1',
        retryAfter: const Duration(seconds: 1),
        automaticRetryScheduled: true,
        retryAttempt: 4,
        retryBudget: 5,
        waitKind: RuntimeNotice.waitKindUsageWindowReset,
      );
      final host = _WakeHost();

      final future = fail(host, attempt: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(isolatedRecovery.activeNotice('session-1')!.retryAttempt, 1);
      expect(timers.last.duration, const Duration(seconds: 15));

      timers.last.fire();
      expect(await future, isTrue);
    });

    test('a short Retry-After never shortens the ladder step', () async {
      final host = _WakeHost();
      final future = fail(host, headers: const {'retry-after': '2'});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        timers.last.duration,
        const Duration(seconds: 15),
        reason: 'the ladder owns the delay; a 2s hint is shorter',
      );

      timers.last.fire();
      expect(await future, isTrue);
    });

    test('a longer Retry-After extends the ladder step', () async {
      final host = _WakeHost();
      final future = fail(host, headers: const {'retry-after': '90'});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(timers.last.duration, const Duration(seconds: 90));

      timers.last.fire();
      expect(await future, isTrue);
    });

    test('a runner without a durable owner never enters the ladder', () async {
      final host = _OwnerlessHost();

      // Parking is immediate: the failure is reported blocked and handed back
      // to the caller, and no ladder wait is scheduled.
      await expectLater(
        Future.sync(() => fail(host, attempt: 0)),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );

      expect(timers, isEmpty);
      final notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.status, RuntimeNoticeStatus.blocked);
      expect(notice.actions, contains(RuntimeNoticeAction.retry));
    });

    test('an ownerless runner does not wait for a missing model', () async {
      final result = expectLater(
        fail(_OwnerlessHost(), statusCode: 404, body: 'model not found'),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(timers, isEmpty);
      await result;
    });

    Future<RunnerRecoveryCoordinator> restoreAndWake(
      _WakeHost host, {
      required RuntimeFailureReason reason,
      String? waitKind,
      required String resumeReason,
      int retryAttempt = 4,
      int retryBudget = 5,
      Duration advance = const Duration(seconds: 40),
    }) async {
      final persisted = PersistedRuntimeStateRepository(isolatedState.db);
      persisted.upsertNotice(
        sessionId: 'session-1',
        requestId: 'turn-1',
        runId: 'run-1',
        status: 'waiting',
        reason: reason.name,
        title: 'Wait',
        message: 'waiting',
        providerInstanceId: 'provider-1',
        resumeAt: clock.add(advance).toUtc().toIso8601String(),
        retryAttempt: retryAttempt,
        retryBudget: retryBudget,
        waitKind: waitKind,
        actions: const ['stop'],
      );
      isolatedRecovery.attachResumeHandler((notice) async {
        isolatedRecovery.emitResuming(
          sessionId: notice.sessionId,
          reason: resumeReason,
          requestId: 'turn-1',
          providerInstanceId: 'provider-1',
        );
      });
      isolatedRecovery.restoreActiveNotices();
      final coordinator = RunnerRecoveryCoordinator(host);
      // The same seed entry resumeSuspended uses, read before the wake notice
      // replaces the saved counters.
      coordinator.seedRestoredRetry(
        isolatedRecovery,
        'session-1',
        resumeReason,
        'turn-1',
      );
      // The restored wait fires at its original deadline: advance the fake
      // clock so the scheduler's UTC recheck claims it instead of rescheduling.
      clock = clock.add(advance);
      timers.last.fire();
      await Future<void>.delayed(Duration.zero);
      return coordinator;
    }

    test('a restored unavailable-model retry parks on failure', () async {
      final host = _SeedHost();
      final through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.modelUnavailable,
        resumeReason: 'auto_resume',
        retryAttempt: 1,
        retryBudget: 1,
      );
      final waits = timers.length;
      final result = expectLater(
        fail(
          host,
          through: through,
          statusCode: 400,
          body: 'Model is unavailable.',
        ),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        timers.length,
        waits,
        reason: 'the restored wake spent the only retry',
      );
      await result;
      final notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.status, RuntimeNoticeStatus.blocked);
      expect(notice.retryAttempt, 1);
      expect(notice.retryBudget, 1);
    });

    test('a restored throttle does not seed the next throttle', () async {
      final host = _SeedHost();
      final through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.rateLimit,
        resumeReason: 'auto_resume',
      );
      final future = fail(
        host,
        through: through,
        statusCode: 429,
        body: 'rate limit exceeded',
        headers: const {'retry-after': '2'},
      );
      await Future<void>.delayed(Duration.zero);
      final notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.status, RuntimeNoticeStatus.waiting);
      expect(notice.retryAttempt, 1);
      expect(notice.retryBudget, 3);
      timers.last.fire();
      expect(await future, isTrue);
    });

    test('a restored usage wait never seeds the transient ladder', () async {
      final host = _SeedHost();
      final through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.rateLimit,
        waitKind: RuntimeNotice.waitKindUsageWindowReset,
        resumeReason: 'auto_resume',
      );

      final future = fail(host, through: through, attempt: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(isolatedRecovery.activeNotice('session-1')!.retryAttempt, 1);
      expect(timers.last.duration, const Duration(seconds: 15));

      timers.last.fire();
      expect(await future, isTrue);
    });

    test('a manual Retry starts from zero', () async {
      final host = _SeedHost();
      final through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.providerUnavailable,
        resumeReason: 'manual_retry',
      );

      final future = fail(host, through: through, attempt: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(isolatedRecovery.activeNotice('session-1')!.retryAttempt, 1);
      expect(timers.last.duration, const Duration(seconds: 15));

      timers.last.fire();
      expect(await future, isTrue);
    });

    test('successive restarts continue one ladder to its end', () async {
      var host = _SeedHost();
      var through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.overloaded,
        resumeReason: 'auto_resume',
      );
      var future = fail(host, through: through);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(isolatedRecovery.activeNotice('session-1')!.retryAttempt, 5);
      expect(timers.last.duration, const Duration(seconds: 60));
      timers.last.fire();
      expect(await future, isTrue);

      // Second restart, now saved at 5/5: it must park, never restart at 1.
      host = _SeedHost();
      through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.overloaded,
        resumeReason: 'auto_resume',
        retryAttempt: 5,
        advance: const Duration(seconds: 60),
      );
      var waits = timers.length;
      await expectLater(
        fail(host, through: through),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      var notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.status, RuntimeNoticeStatus.blocked);
      expect(notice.retryAttempt, 5);
      expect(notice.message, contains('5 attempts'));
      expect(timers.length, waits, reason: 'no sixth wait after restart');

      // Third restart stays at the same bound.
      host = _SeedHost();
      through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.overloaded,
        resumeReason: 'auto_resume',
        retryAttempt: 5,
        advance: const Duration(seconds: 60),
      );
      waits = timers.length;
      await expectLater(
        fail(host, through: through),
        throwsA(isA<RuntimeRecoveryRequired>()),
      );
      notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.retryAttempt, 5);
      expect(timers.length, waits, reason: 'still no sixth wait');
    });

    test('a non-temporary next failure starts its own bound', () async {
      final host = _SeedHost();
      final through = await restoreAndWake(
        host,
        reason: RuntimeFailureReason.timeout,
        resumeReason: 'auto_resume',
      );

      final future = fail(
        host,
        through: through,
        statusCode: 429,
        body: 'rate limit exceeded',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final notice = isolatedRecovery.activeNotice('session-1')!;
      expect(notice.retryAttempt, 1);
      expect(notice.retryBudget, 3);
      expect(timers.last.duration.inSeconds, 60);

      timers.last.fire();
      expect(await future, isTrue);
    });
  });
}

/// A timer whose firing is driven by the test, so the requested wait duration
/// and its cancellation are observable without sleeping.
class _RecordingWaitTimer implements Timer {
  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  _RecordingWaitTimer(this.duration, this._callback);

  void fire() {
    if (_active) _callback();
  }

  @override
  bool get isActive => _active;

  @override
  void cancel() {
    _active = false;
  }

  @override
  int get tick => 0;
}
