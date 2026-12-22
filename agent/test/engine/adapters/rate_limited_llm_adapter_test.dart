import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_dispatch_hold_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/rate_limited_llm_adapter.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

/// Counts the real upstream calls; it is the dispatch gate's observable.
class _CountingAdapter extends LLMAdapter {
  int calls = 0;

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 128000;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    calls++;
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }
}

void main() {
  group('RateLimitedLLMAdapter durable provider hold', () {
    late AgentStateDatabase state;
    late DateTime now;

    setUp(() {
      state = AgentStateDatabase.inMemory();
      now = DateTime.utc(2026, 12, 17, 12);
    });

    tearDown(() => state.dispose());

    ProviderRateLimiter buildLimiter() => ProviderRateLimiter(
      now: () => now,
      holdRepository: ProviderDispatchHoldRepository(
        state.db,
        now: () => now,
      ),
    );

    test(
      'an RPM-0 session cannot dispatch before a reset another session learned',
      () async {
        final limiterA = buildLimiter();
        // Session A on the instance learns the provider reset.
        limiterA.recordUsageHoldUntil(
          'inst-a',
          now.add(const Duration(seconds: 6593)),
        );
        // Stopping A and rebuilding the runtime never drops the hold.
        limiterA.reset('session-a');
        final limiterB = buildLimiter();

        final adapter = _CountingAdapter();
        final notices = <({Duration retryAfter, int? limit})>[];
        final cancel = Completer<void>();
        final wrapped = RateLimitedLLMAdapter(
          adapter,
          providerInstanceId: 'inst-a',
          requestsPerMinute: 0,
          limiter: limiterB,
          cancelToken: () => cancel.future,
          onRateLimited:
              ({
                required String providerInstanceId,
                required Duration retryAfter,
                int? limit,
                DateTime? usageHoldUntil,
              }) async {
                notices.add((retryAfter: retryAfter, limit: limit));
                return null;
              },
        );

        final future = wrapped.generateResponse(const []);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(adapter.calls, 0, reason: 'RPM 0 must not bypass the hold');
        expect(notices, hasLength(1));
        expect(
          notices.single.retryAfter.inSeconds,
          inInclusiveRange(6592, 6594),
          reason: 'the notice names the provider reset, not an RPM delay',
        );
        expect(
          notices.single.limit,
          isNull,
          reason: 'no fabricated local requests-per-minute limit',
        );

        cancel.complete();
        await expectLater(future, throwsA(isA<RateLimitCancelled>()));
        expect(adapter.calls, 0);

        // A different instance is unaffected by the hold.
        final otherAdapter = _CountingAdapter();
        final other = RateLimitedLLMAdapter(
          otherAdapter,
          providerInstanceId: 'inst-b',
          requestsPerMinute: 0,
          limiter: limiterB,
        );
        await other.generateResponse(const []);
        expect(otherAdapter.calls, 1);

        // At/after expiry the held instance dispatches again.
        now = now.add(const Duration(seconds: 6594));
        final recoveredAdapter = _CountingAdapter();
        final recovered = RateLimitedLLMAdapter(
          recoveredAdapter,
          providerInstanceId: 'inst-a',
          requestsPerMinute: 0,
          limiter: buildLimiter(),
        );
        await recovered.generateResponse(const []);
        expect(recoveredAdapter.calls, 1);
      },
    );

    test('a streaming dispatch is held by the same durable hold', () async {
      buildLimiter().recordUsageHoldUntil(
        'inst-a',
        now.add(const Duration(seconds: 600)),
      );
      final limiter = buildLimiter();
      final adapter = _CountingAdapter();
      final cancel = Completer<void>();
      final wrapped = RateLimitedLLMAdapter(
        adapter,
        providerInstanceId: 'inst-a',
        requestsPerMinute: 0,
        limiter: limiter,
        cancelToken: () => cancel.future,
      );

      final future = wrapped.generateStream(const []).toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(adapter.calls, 0);
      cancel.complete();
      await expectLater(future, throwsA(isA<RateLimitCancelled>()));
      expect(adapter.calls, 0);
    });

    test('a refused wait completion cancels before dispatch', () async {
      final limiter = buildLimiter();
      limiter.recordUsageHoldUntil(
        'inst-a',
        now.add(const Duration(milliseconds: 200)),
      );
      final adapter = _CountingAdapter();
      const parked = (
        workItemId: 'work-a',
        runId: 'run-a',
        generation: 7,
        requestId: 'turn-a',
      );
      ParkedWaitOwner? completedWith;
      final wrapped = RateLimitedLLMAdapter(
        adapter,
        providerInstanceId: 'inst-a',
        requestsPerMinute: 0,
        limiter: limiter,
        onRateLimited:
            ({
              required String providerInstanceId,
              required Duration retryAfter,
              int? limit,
              DateTime? usageHoldUntil,
            }) async => parked,
        onWaitCompleted: (owner) {
          completedWith = owner;
          return false;
        },
      );
      final advance = Timer(
        const Duration(milliseconds: 100),
        () => now = now.add(const Duration(milliseconds: 200)),
      );
      await expectLater(
        wrapped.generateResponse(const []),
        throwsA(isA<RateLimitCancelled>()),
      );
      advance.cancel();
      expect(completedWith, parked, reason: 'the wait end sees its own owner');
      expect(adapter.calls, 0, reason: 'a refused claim never dispatches');
    });

    test('a wait that parked no owner still dispatches', () async {
      final limiter = buildLimiter();
      limiter.recordUsageHoldUntil(
        'inst-a',
        now.add(const Duration(milliseconds: 200)),
      );
      final adapter = _CountingAdapter();
      ParkedWaitOwner? completedWith;
      var completed = false;
      final wrapped = RateLimitedLLMAdapter(
        adapter,
        providerInstanceId: 'inst-a',
        requestsPerMinute: 0,
        limiter: limiter,
        onRateLimited:
            ({
              required String providerInstanceId,
              required Duration retryAfter,
              int? limit,
              DateTime? usageHoldUntil,
            }) async => null,
        onWaitCompleted: (owner) {
          completedWith = owner;
          completed = true;
          return true;
        },
      );
      final advance = Timer(
        const Duration(milliseconds: 100),
        () => now = now.add(const Duration(milliseconds: 200)),
      );
      await wrapped.generateResponse(const []);
      advance.cancel();
      expect(completed, isTrue);
      expect(completedWith, isNull);
      expect(adapter.calls, 1);
    });
  });
}
