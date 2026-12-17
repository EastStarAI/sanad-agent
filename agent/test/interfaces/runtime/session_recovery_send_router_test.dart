import 'package:test/test.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_send_router.dart';

void main() {
  late AgentStateDatabase state;
  late DateTime clock;
  late ProviderRateLimiter limiter;
  late RuntimeRecoveryService recovery;
  const router = SessionRecoverySendRouter();

  setUp(() {
    state = AgentStateDatabase.inMemory();
    clock = DateTime.utc(2026, 12, 17, 12);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    repo.createInstance(
      ProviderInstance(
        id: 'inst-a',
        templateId: 'openai',
        displayName: 'inst-a',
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
      holdRepository: ProviderDispatchHoldRepository(state.db, now: () => clock),
    );
    recovery = RuntimeRecoveryService(
      repo,
      limiter,
      now: () => clock,
      autoFailoverEnabled: false,
    );
  });

  tearDown(() => state.dispose());

  void openUsageWindowWait() {
    limiter.recordUsageHoldUntil(
      'inst-a',
      clock.add(const Duration(seconds: 6593)),
    );
    recovery.reportFailure(
      sessionId: 's-1',
      reason: RuntimeFailureReason.rateLimit,
      providerInstanceId: 'inst-a',
      retryAfter: const Duration(seconds: 6593),
      automaticRetryScheduled: true,
      retryAttempt: 1,
      retryBudget: 3,
      waitKind: RuntimeNotice.waitKindUsageWindowReset,
    );
  }

  test('a send that stays on the held provider queues behind the wait', () {
    openUsageWindowWait();

    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-1',
        automaticDelivery: true,
        requestedProviderInstanceId: null,
      ),
      isFalse,
      reason: 'no provider stated still means the held provider',
    );
    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-1',
        automaticDelivery: true,
        requestedProviderInstanceId: 'inst-a',
      ),
      isFalse,
    );
  });

  test('an explicit switch to another provider keeps waking the turn', () {
    openUsageWindowWait();

    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-1',
        automaticDelivery: true,
        requestedProviderInstanceId: 'inst-b',
      ),
      isTrue,
    );
  });

  test('an ordinary throttle wait still wakes even with its cooldown', () {
    limiter.recordProviderCooldown('inst-a', const Duration(seconds: 30));
    recovery.reportFailure(
      sessionId: 's-1',
      reason: RuntimeFailureReason.rateLimit,
      providerInstanceId: 'inst-a',
      retryAfter: const Duration(seconds: 30),
      automaticRetryScheduled: true,
      retryAttempt: 1,
      retryBudget: 3,
    );

    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-1',
        automaticDelivery: true,
        requestedProviderInstanceId: 'inst-a',
      ),
      isTrue,
    );
  });

  test('an explicit queue and a session without recovery never wake', () {
    openUsageWindowWait();

    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 's-1',
        automaticDelivery: false,
        requestedProviderInstanceId: 'inst-b',
      ),
      isFalse,
    );
    expect(
      router.wakesWaitingTurn(
        recovery: recovery,
        sessionId: 'no-notice',
        automaticDelivery: true,
        requestedProviderInstanceId: 'inst-b',
      ),
      isFalse,
    );
  });
}
